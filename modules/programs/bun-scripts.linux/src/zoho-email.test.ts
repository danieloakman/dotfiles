import { describe, expect, test as it } from 'bun:test';
import { buildSearchKey, formatMailTable, summarizeMail, ZOHO_MAIL_SCOPES } from './zoho-email';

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

describe('ZOHO_MAIL_SCOPES', () => {
	it('lists documented scopes for Self Client', () => {
		expect(ZOHO_MAIL_SCOPES).toContain('ZohoMail.accounts.READ');
		expect(ZOHO_MAIL_SCOPES).toContain('ZohoMail.folders.READ');
		expect(ZOHO_MAIL_SCOPES).toContain('ZohoMail.messages.READ');
		expect(ZOHO_MAIL_SCOPES).toContain('ZohoMail.messages.CREATE');
	});
});
