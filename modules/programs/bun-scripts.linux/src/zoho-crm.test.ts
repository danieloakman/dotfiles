import { describe, expect, test as it } from 'bun:test';
import {
	buildSearchCoql,
	cellValue,
	DEFAULT_FIELDS,
	escapeCoqlLiteral,
	formatTable,
	parseCoqlFields,
	parseModule,
	parseRecordData,
	parseRecordId
} from './zoho-crm';
import { formBody } from './utils/zoho-auth';
import { isPlanOrPermissionError, summarizeZohoError } from './utils/zoho-http';

describe('parseModule', () => {
	it('normalises known modules', () => {
		expect(parseModule('Leads')).toBe('leads');
		expect(parseModule('DEALS')).toBe('deals');
		expect(parseModule('contacts')).toBe('contacts');
	});
	it('rejects unknown', () => {
		expect(() => parseModule('notes')).toThrow(/Unknown module/);
		expect(() => parseModule('')).toThrow(/Unknown module/);
	});
});

describe('parseRecordData', () => {
	it('parses objects', () => {
		expect(parseRecordData('{"Last_Name":"Doe"}')).toEqual({ Last_Name: 'Doe' });
	});
	it('rejects arrays and invalid JSON', () => {
		expect(() => parseRecordData('[]')).toThrow(/JSON object/);
		expect(() => parseRecordData('not-json')).toThrow(/valid JSON/);
		expect(() => parseRecordData('')).toThrow(/Provide --data/);
	});
});

describe('parseRecordId', () => {
	it('accepts digit ids', () => {
		expect(parseRecordId('70350000000375001')).toBe('70350000000375001');
	});
	it('rejects path traversal / non-digits', () => {
		expect(() => parseRecordId('../Users')).toThrow(/Invalid record id/);
		expect(() => parseRecordId('Leads/1')).toThrow(/Invalid record id/);
		expect(() => parseRecordId('abc')).toThrow(/Invalid record id/);
		expect(() => parseRecordId('')).toThrow(/Invalid record id/);
	});
});

describe('parseCoqlFields', () => {
	it('accepts allowlisted names', () => {
		expect(parseCoqlFields('id,Last_Name,Email')).toEqual(['id', 'Last_Name', 'Email']);
	});
	it('rejects COQL injection fragments', () => {
		expect(() => parseCoqlFields('id) Contacts where 1=1 --')).toThrow(/Invalid field name/);
		expect(() => parseCoqlFields('id) from Contacts where 1=1 --')).toThrow(/Invalid field name/);
		expect(() => parseCoqlFields('Last_Name;DROP')).toThrow(/Invalid field name/);
		expect(() => parseCoqlFields('a-b')).toThrow(/Invalid field name/);
	});
});

describe('formatTable / cellValue', () => {
	it('flattens nested name objects', () => {
		expect(cellValue({ name: 'Acme', id: '1' })).toBe('Acme');
		expect(cellValue(null)).toBe('');
		expect(cellValue(42)).toBe('42');
	});
	it('renders header and rows', () => {
		const out = formatTable(
			[
				{ id: '1', Last_Name: 'Doe', Account_Name: { name: 'Acme' } },
				{ id: '2', Last_Name: 'Ray', Account_Name: { name: 'Beta' } }
			],
			{ columns: ['id', 'Last_Name', 'Account_Name'] }
		);
		expect(out).toBe('id\tLast_Name\tAccount_Name\n1\tDoe\tAcme\n2\tRay\tBeta');
	});
	it('handles empty', () => {
		expect(formatTable([])).toBe('(no records)');
	});
});

describe('buildSearchCoql', () => {
	it('builds like clauses and escapes quotes / wildcards', () => {
		expect(escapeCoqlLiteral("O'Brien_100%")).toBe("O''Brien\\_100\\%");
		const q = buildSearchCoql('leads', "O'Brien", DEFAULT_FIELDS.leads, 10);
		expect(q).toContain('from Leads');
		expect(q).toContain("Last_Name like '%O''Brien%'");
		expect(q).toContain('limit 10');
		expect(q.startsWith('select ')).toBe(true);
	});
	it('rejects empty word', () => {
		expect(() => buildSearchCoql('leads', '  ', DEFAULT_FIELDS.leads, 5)).toThrow(/search word/);
	});
	it('never interpolates free-form fields into COQL', () => {
		expect(() => buildSearchCoql('leads', 'x', 'id) Contacts where 1=1 --', 5)).toThrow(
			/Invalid field name/
		);
	});
});

describe('formBody', () => {
	it('joins with & and encodes', () => {
		expect(formBody({ a: '1', b: 'x y' })).toBe('a=1&b=x%20y');
		expect(formBody({ grant_type: 'refresh_token' })).toBe('grant_type=refresh_token');
	});
});

describe('summarizeZohoError / isPlanOrPermissionError', () => {
	it('summarizes structured errors without dumping bodies', () => {
		expect(
			summarizeZohoError({ data: [{ code: 'INVALID_TOKEN', message: 'invalid oauth token' }] }, 401)
		).toBe('Zoho API 401: INVALID_TOKEN — invalid oauth token');
		expect(summarizeZohoError({ error: 'access_denied' }, 403)).toBe('Zoho API 403: access_denied');
	});
	it('uses structured fields for plan/permission (not 2xx substring scan)', () => {
		expect(isPlanOrPermissionError(403, {})).toBe(true);
		expect(isPlanOrPermissionError(401, {})).toBe(true);
		expect(
			isPlanOrPermissionError(400, { status: { code: 400, description: 'Permission denied' } })
		).toBe(true);
		expect(
			isPlanOrPermissionError(200, {
				data: [{ note: 'upgrade your plan for more features' }]
			})
		).toBe(false);
		expect(
			isPlanOrPermissionError(404, { status: { code: 404, description: 'Invalid Input' } })
		).toBe(false);
	});
});
