import { describe, expect, test as it } from 'bun:test';
import {
	buildSearchCoql,
	cellValue,
	DEFAULT_FIELDS,
	formatTable,
	parseModule,
	parseRecordData
} from './zoho-crm';
import { formBody } from './utils/zoho-auth';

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
	it('builds like clauses and escapes quotes', () => {
		const q = buildSearchCoql('leads', "O'Brien", DEFAULT_FIELDS.leads, 10);
		expect(q).toContain('from Leads');
		expect(q).toContain("Last_Name like '%O''Brien%'");
		expect(q).toContain('limit 10');
		expect(q.startsWith('select ')).toBe(true);
	});
	it('rejects empty word', () => {
		expect(() => buildSearchCoql('leads', '  ', DEFAULT_FIELDS.leads, 5)).toThrow(/search word/);
	});
});

describe('formBody', () => {
	it('joins with & and encodes', () => {
		expect(formBody({ a: '1', b: 'x y' })).toBe('a=1&b=x%20y');
		expect(formBody({ grant_type: 'refresh_token' })).toBe('grant_type=refresh_token');
	});
});
