import { describe, expect, test as it } from 'bun:test';
import { mkdtempSync, rmSync } from 'fs';
import { tmpdir } from 'os';
import { join } from 'path';
import {
	assertSafeAttachmentId,
	buildSearchKey,
	formatMailTable,
	requireSendFlag,
	resolveDownloadPath,
	summarizeMail,
	ZOHO_MAIL_SCOPES
} from './zoho-email';

describe('buildSearchKey', () => {
	it('wraps free text as content:', () => {
		expect(buildSearchKey('invoice')).toBe('content:invoice');
		expect(buildSearchKey('  hello world ')).toBe('content:hello world');
	});
	it('passes through Zoho syntax', () => {
		expect(buildSearchKey('sender:boss@example.com')).toBe('sender:boss@example.com');
		expect(buildSearchKey('subject:quote')).toBe('subject:quote');
	});
	it('rejects empty', () => {
		expect(() => buildSearchKey('   ')).toThrow(/search query/);
	});
});

describe('summarizeMail / formatMailTable', () => {
	it('picks summary fields', () => {
		expect(
			summarizeMail({
				messageId: 99,
				folderId: 1,
				subject: 'Hi',
				fromAddress: 'a@b.com',
				extra: 'drop'
			})
		).toEqual({
			messageId: 99,
			folderId: 1,
			subject: 'Hi',
			fromAddress: 'a@b.com',
			toAddress: undefined,
			summary: undefined,
			receivedtime: undefined,
			hasAttachment: undefined,
			status: undefined
		});
	});
	it('renders table', () => {
		const out = formatMailTable([
			{ messageId: '1', folderId: '2', fromAddress: 'a@b.com', subject: 'Hello', status: 'read' }
		]);
		expect(out).toContain('messageId\tfolderId\tfromAddress\tsubject\tstatus');
		expect(out).toContain('1\t2\ta@b.com\tHello\tread');
	});
	it('empty', () => {
		expect(formatMailTable([])).toBe('(no messages)');
	});
});

describe('attachment path guards', () => {
	it('rejects unsafe attachmentId', () => {
		expect(() => assertSafeAttachmentId('a/../../tmp/pwn')).toThrow(/Invalid attachmentId/);
		expect(() => assertSafeAttachmentId('../x')).toThrow(/Invalid attachmentId/);
		expect(() => assertSafeAttachmentId('has space')).toThrow(/Invalid attachmentId/);
		expect(assertSafeAttachmentId('138907275303090130')).toBe('138907275303090130');
	});
	it('keeps -o under cwd', () => {
		const cwd = mkdtempSync(join(tmpdir(), 'zoho-dl-'));
		try {
			expect(resolveDownloadPath('inbox/a.pdf', 'att1', cwd)).toBe(join(cwd, 'inbox/a.pdf'));
			expect(resolveDownloadPath(undefined, 'att1', cwd)).toBe(join(cwd, 'zoho-att-att1'));
			expect(() => resolveDownloadPath('../outside', 'att1', cwd)).toThrow(/under cwd/);
			expect(() => resolveDownloadPath('/etc/passwd', 'att1', cwd)).toThrow(/under cwd/);
		} finally {
			rmSync(cwd, { recursive: true, force: true });
		}
	});
});

describe('requireSendFlag', () => {
	it('allows draft always; send only with --send', () => {
		expect(() => requireSendFlag('draft', false)).not.toThrow();
		expect(() => requireSendFlag('send', true)).not.toThrow();
		expect(() => requireSendFlag('send', false)).toThrow(/without --send/);
	});
});

describe('ZOHO_MAIL_SCOPES', () => {
	it('lists documented scopes for Self Client', () => {
		expect(ZOHO_MAIL_SCOPES).toContain('ZohoMail.accounts.READ');
		expect(ZOHO_MAIL_SCOPES).toContain('ZohoMail.folders.READ');
		expect(ZOHO_MAIL_SCOPES).toContain('ZohoMail.messages.READ');
		expect(ZOHO_MAIL_SCOPES).toContain('ZohoMail.messages.CREATE');
	});
});
