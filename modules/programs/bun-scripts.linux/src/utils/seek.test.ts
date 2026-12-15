import { afterEach, describe, expect, test as it } from 'bun:test';
import {
	SeekBlockedError,
	classifySeekBlock,
	fetchSeekJobDetail,
	parseSeekJobId,
	searchSeekJobs
} from './seek';

const realFetch = globalThis.fetch;
afterEach(() => {
	globalThis.fetch = realFetch;
});

function mockFetch(res: Response) {
	globalThis.fetch = (async () => res) as unknown as typeof fetch;
}

const BLOCK_HTML = '<title>Attention Required! | Cloudflare</title> Sorry, you have been blocked';
const CHALLENGE_HTML = '<title>Just a moment...</title>';

describe('parseSeekJobId', () => {
	it('accepts ids and old/new host urls', () => {
		expect(parseSeekJobId('96444218')).toBe(96444218);
		expect(parseSeekJobId('https://au.seek.com/job/96444218')).toBe(96444218);
		expect(parseSeekJobId('https://www.seek.com.au/job/96444218')).toBe(96444218);
	});
});

describe('classifySeekBlock', () => {
	it('hard block without server header', () => {
		expect(classifySeekBlock(new Headers(), BLOCK_HTML)).toBe('blocked');
	});
	it('challenge by body or cf-mitigated header', () => {
		expect(classifySeekBlock(new Headers(), CHALLENGE_HTML)).toBe('challenge');
		expect(classifySeekBlock(new Headers({ 'cf-mitigated': 'challenge' }), '')).toBe('challenge');
	});
	it('null for ordinary bodies', () => {
		expect(classifySeekBlock(new Headers(), 'Internal error')).toBeNull();
	});
});

describe('seek http errors', () => {
	it('search: block page throws SeekBlockedError (no server header)', async () => {
		mockFetch(new Response(BLOCK_HTML, { status: 403 }));
		const err = await searchSeekJobs({ keywords: 'ts' }).catch((e) => e);
		expect(err).toBeInstanceOf(SeekBlockedError);
		expect(err.kind).toBe('blocked');
		expect(err.message).toContain('403');
		expect(err.message).toContain('/api/jobsearch/v5/search');
		expect(err.message).toContain('do not retry');
	});

	it('detail: challenge is not labelled a permanent block', async () => {
		mockFetch(new Response(CHALLENGE_HTML, { status: 403 }));
		const err = await fetchSeekJobDetail(1).catch((e) => e);
		expect(err).toBeInstanceOf(SeekBlockedError);
		expect(err.kind).toBe('challenge');
		expect(err.message).not.toContain('do not retry');
		expect(err.message).toContain('/graphql');
	});

	it('generic non-ok throws plain Error with status and endpoint', async () => {
		mockFetch(new Response('oops', { status: 500, statusText: 'Server Error' }));
		const err = await fetchSeekJobDetail(42).catch((e) => e);
		expect(err).not.toBeInstanceOf(SeekBlockedError);
		expect(err.message).toBe(
			'SEEK GraphQL HTTP 500 Server Error at https://au.seek.com/graphql for job 42'
		);
	});
});

describe('seek happy paths', () => {
	it('search parses hits', async () => {
		mockFetch(
			Response.json({ totalCount: 1, data: [{ id: '7', title: 'Dev', companyName: 'Acme' }] })
		);
		const r = await searchSeekJobs({ keywords: 'ts' });
		expect(r.totalCount).toBe(1);
		expect(r.jobs[0]).toMatchObject({ id: 7, title: 'Dev', company: 'Acme' });
	});

	it('detail returns null when job missing', async () => {
		mockFetch(Response.json({ data: { jobDetails: { job: null } } }));
		expect(await fetchSeekJobDetail(7)).toBeNull();
	});
});
