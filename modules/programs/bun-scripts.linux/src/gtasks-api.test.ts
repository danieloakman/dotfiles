import { describe, expect, test as it } from 'bun:test';
import { editTitle, parseTime, withTime } from './gtasks-api';

describe('parseTime', () => {
	it('pads and validates', () => {
		expect(parseTime('9:05')).toBe('09:05');
		expect(parseTime('23:59')).toBe('23:59');
		expect(() => parseTime('24:00')).toThrow();
		expect(() => parseTime('9:60')).toThrow();
		expect(() => parseTime('abc')).toThrow();
	});
});

describe('withTime', () => {
	it('adds, replaces, removes', () => {
		expect(withTime('Call', '09:00')).toBe('Call @ 09:00');
		expect(withTime('Call @ 09:00', '10:30')).toBe('Call @ 10:30');
		expect(withTime('Call @ 09:00')).toBe('Call');
	});
});

describe('editTitle', () => {
	it('preserves suffix on title change', () => {
		expect(editTitle('Old @ 09:00', { title: 'New' })).toBe('New @ 09:00');
	});
	it('honours explicit suffix in new title', () => {
		expect(editTitle('Old @ 09:00', { title: 'New @ 11:00' })).toBe('New @ 11:00');
	});
	it('replaces, clears, and drops on clear-due', () => {
		expect(editTitle('Old @ 09:00', { time: '10:00' })).toBe('Old @ 10:00');
		expect(editTitle('Old @ 09:00', { clearTime: true })).toBe('Old');
		expect(editTitle('Old @ 09:00', { clearDue: true })).toBe('Old');
	});
	it('leaves untimed titles alone', () => {
		expect(editTitle('Old', { title: 'New' })).toBe('New');
	});
});
