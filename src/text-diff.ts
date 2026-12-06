export interface TextChange {
	start: number;
	end: number;
	replacement: string;
}

/**
 * Returns the smallest single replacement that turns `before` into `after`, or `null` when they
 * are equal. Keeping the change small preserves cursors and folds in the text editor.
 */
export function diffText(before: string, after: string): TextChange | null {
	if (before === after) return null;

	const limit = Math.min(before.length, after.length);
	let prefix = 0;
	while (prefix < limit && before[prefix] === after[prefix]) prefix++;

	let suffix = 0;
	while (
		suffix < limit - prefix &&
		before[before.length - 1 - suffix] === after[after.length - 1 - suffix]
	) {
		suffix++;
	}

	return {
		start: prefix,
		end: before.length - suffix,
		replacement: after.slice(prefix, after.length - suffix)
	};
}
