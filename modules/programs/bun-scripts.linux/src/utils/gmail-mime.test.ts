import { describe, expect, test as it } from 'bun:test';
import {
	bareEmail,
	buildMime,
	encodeAddress,
	encodeHeaderText,
	extractBodies,
	parseAddressFlags,
	plainBody,
	prefixSubject,
	quoteText,
	referencesFor,
	replyRecipients,
	splitAddresses
} from './gmail-mime';
import { foldStdinArgs, labelDelta, parseColor } from './gmail-cmds';
import { resolveLabelRefs } from './gmail-write';

const b64url = (s: string) => Buffer.from(s).toString('base64url');

describe('addresses', () => {
	it('splits on top-level commas', () => {
		expect(splitAddresses('"Doe, Jo" <jo@x.com>, a@b.com')).toEqual([
			'"Doe, Jo" <jo@x.com>',
			'a@b.com'
		]);
	});
	it('extracts bare email', () => {
		expect(bareEmail('Jo <JO@X.com>')).toBe('jo@x.com');
	});
	it('rejects bad address and header injection', () => {
		expect(() => parseAddressFlags(['nope'])).toThrow();
		expect(() => parseAddressFlags(['a@b.com\r\nBcc: x@y.com'])).toThrow();
	});
	it('encodes non-ascii names', () => {
		expect(encodeAddress('Zoë <z@x.com>')).toMatch(/^=\?UTF-8\?B\?.+\?= <z@x.com>$/);
		expect(encodeAddress('Doe, Jo <jo@x.com>')).toBe('"Doe, Jo" <jo@x.com>');
		expect(encodeHeaderText('plain')).toBe('plain');
	});
});

describe('buildMime', () => {
	it('builds single plain part', () => {
		const m = buildMime({ to: ['a@b.com'], subject: 'Hi', text: 'hello' });
		expect(m).toContain('To: a@b.com');
		expect(m).toContain('Content-Type: text/plain; charset="UTF-8"');
		expect(m).toContain(Buffer.from('hello').toString('base64'));
		expect(m).not.toContain('multipart');
	});
	it('builds alternative with html', () => {
		const m = buildMime({ to: ['a@b.com'], subject: 'Hi', text: 't', html: '<b>t</b>' });
		expect(m).toContain('multipart/alternative');
		expect(m).toContain('text/html');
	});
	it('builds mixed with attachment and threading headers', () => {
		const m = buildMime({
			to: ['a@b.com'],
			cc: ['c@d.com'],
			subject: 'Re: x',
			text: 'hi',
			attachments: [
				{ filename: 'a "q".txt', mimeType: 'text/plain', data: new Uint8Array([104, 105]) }
			],
			inReplyTo: '<m1@x>',
			references: '<m0@x> <m1@x>'
		});
		expect(m).toContain('multipart/mixed');
		expect(m).toContain('Cc: c@d.com');
		expect(m).toContain('In-Reply-To: <m1@x>');
		expect(m).toContain('References: <m0@x> <m1@x>');
		expect(m).toContain('filename="a \\"q\\".txt"');
		expect(m).toContain('aGk=');
	});
	it('encodes unicode subject and requires recipients', () => {
		expect(buildMime({ to: ['a@b.com'], subject: 'Café', text: '' })).toContain(
			'Subject: =?UTF-8?B?'
		);
		expect(() => buildMime({ to: [], subject: 's', text: '' })).toThrow('No recipients');
		expect(() => buildMime({ to: ['a@b.com'], subject: 'x\r\nBcc: e@f.com', text: '' })).toThrow();
	});
});

describe('reply helpers', () => {
	it('prefixes subjects once', () => {
		expect(prefixSubject('Hello', 'Re')).toBe('Re: Hello');
		expect(prefixSubject('RE: Hello', 'Re')).toBe('RE: Hello');
		expect(prefixSubject('Fwd: Hello', 'Fwd')).toBe('Fwd: Hello');
	});
	it('quotes and chains references', () => {
		expect(quoteText('a\n\nb')).toBe('> a\n>\n> b');
		expect(referencesFor({ messageId: '<2>', references: '<1>' })).toBe('<1> <2>');
		expect(referencesFor({ messageId: '<2>', references: '' })).toBe('<2>');
	});
	const orig = {
		from: 'Al <al@x.com>',
		replyTo: '',
		to: 'me@g.com, bo@x.com',
		cc: 'cy@x.com, al@x.com'
	};
	it('reply goes to sender; reply-all adds others minus self', () => {
		expect(replyRecipients(orig, 'me@g.com', false)).toEqual({ to: ['Al <al@x.com>'], cc: [] });
		expect(replyRecipients(orig, 'me@g.com', true)).toEqual({
			to: ['Al <al@x.com>'],
			cc: ['bo@x.com', 'cy@x.com']
		});
	});
	it('honors Reply-To and own messages', () => {
		expect(replyRecipients({ ...orig, replyTo: 'list@x.com' }, 'me@g.com', false).to).toEqual([
			'list@x.com'
		]);
		expect(replyRecipients({ ...orig, from: 'me@g.com' }, 'me@g.com', false).to).toEqual([
			'bo@x.com'
		]);
	});
});

describe('extractBodies', () => {
	it('finds text and html, skips attachments', () => {
		const b = extractBodies({
			mimeType: 'multipart/mixed',
			parts: [
				{
					mimeType: 'multipart/alternative',
					parts: [
						{ mimeType: 'text/plain', body: { data: b64url('plain') } },
						{ mimeType: 'text/html', body: { data: b64url('<p>h</p>') } }
					]
				},
				{
					mimeType: 'text/plain',
					filename: 'a.txt',
					body: { attachmentId: 'x', data: b64url('att') }
				}
			]
		});
		expect(b).toEqual({ text: 'plain', html: '<p>h</p>' });
	});
	it('falls back to stripped html', () => {
		expect(plainBody({ html: '<p>a&amp;b</p><p>c</p>' })).toBe('a&b\nc\n');
	});
});

describe('resolveLabelRefs', () => {
	const labels = [
		{ id: 'Label_1', name: 'Work' },
		{ id: 'Label_2', name: 'work/sub' }
	];
	it('resolves names, ids and system labels', () => {
		expect(resolveLabelRefs(['work', 'Label_2', 'inbox'], labels)).toEqual([
			'Label_1',
			'Label_2',
			'INBOX'
		]);
	});
	it('errors on unknown', () => {
		expect(() => resolveLabelRefs(['nope'], labels)).toThrow('No label');
	});
});

describe('cli helpers', () => {
	it('folds bare - after body flags', () => {
		expect(foldStdinArgs(['-b', '-', '--subject', 'x', '--body-file', '-'])).toEqual([
			'--body=-',
			'--subject',
			'x',
			'--body-file=-'
		]);
	});
	const none = {
		read: false,
		unread: false,
		star: false,
		unstar: false,
		archive: false,
		unarchive: false,
		spam: false,
		notSpam: false
	};
	it('maps flags to label deltas', async () => {
		expect(await labelDelta({ ...none, read: true, star: true, archive: true })).toEqual({
			add: ['STARRED'],
			remove: ['UNREAD', 'INBOX']
		});
		expect(await labelDelta({ ...none, unread: true, unarchive: true })).toEqual({
			add: ['UNREAD', 'INBOX'],
			remove: []
		});
	});
	it('rejects conflicting flags', async () => {
		await expect(labelDelta({ ...none, read: true, unread: true })).rejects.toThrow('conflict');
	});
	it('validates colors', () => {
		expect(parseColor('#16A766')).toBe('#16a766');
		expect(() => parseColor('red')).toThrow();
	});
});
