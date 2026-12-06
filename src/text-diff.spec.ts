import { describe, expect, it } from 'vitest';

import { diffText } from './text-diff';

function apply(before: string, change: { start: number; end: number; replacement: string }) {
	return before.slice(0, change.start) + change.replacement + before.slice(change.end);
}

describe('diffText', () => {
	it('returns null for equal texts', () => {
		expect(diffText('a', 'a')).toBeNull();
	});

	it('detects an appended line', () => {
		const change = diffText('Table a {}\n', 'Table a {}\nRef: a.id > b.id\n');
		expect(change).toEqual({ start: 11, end: 11, replacement: 'Ref: a.id > b.id\n' });
	});

	it('detects a removed middle section', () => {
		const change = diffText('abcXYZdef', 'abcdef');
		expect(change).toEqual({ start: 3, end: 6, replacement: '' });
	});

	it('does not overlap prefix and suffix on repeated characters', () => {
		const before = 'aaa';
		const after = 'aaaa';
		const change = diffText(before, after)!;
		expect(apply(before, change)).toBe(after);
	});

	it('round-trips arbitrary edits', () => {
		const cases: [string, string][] = [
			['', 'x'],
			['x', ''],
			['hello world', 'hello brave new world'],
			['abab', 'ab']
		];
		for (const [before, after] of cases) {
			expect(apply(before, diffText(before, after)!)).toBe(after);
		}
	});
});
