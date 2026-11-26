import type { Column, TicketColour } from '../types';
import { columns } from '../types';

// Each stage's colour, for the status boxes and the progress bars. Each reaches
// 3:1 against the column's #eceef1 and against white (WCAG 1.4.11): grey 5.26
// and 6.11, yellow 3.47 and 4.03, orange 4.04 and 4.70, green 4.37 and 5.08.
// The grey is the one the rest of the board uses.
export const stageColours: Record<Column, string> = {
	backlog: '#59636e',
	todo: '#9a7b00',
	in_progress: '#c25100',
	done: '#1a7f37'
};

// Each ticket colour gives its card a background (the tint) and a border one
// shade darker, so a pale card stays apart from the grey column. On every tint
// the card's text, muted text and red "Overdue" label reach 4.5:1 (WCAG
// 1.4.3), and the stage colours, the selection outline and the decision line's
// orange reach 3:1 (1.4.11); the tests check each.
export const ticketTints: Record<TicketColour, { tint: string; border: string }> = {
	red: { tint: '#ffebe9', border: '#ffcecb' },
	orange: { tint: '#fff0e0', border: '#ffd1ac' },
	yellow: { tint: '#fff8c5', border: '#eed888' },
	green: { tint: '#dafbe1', border: '#aceebb' },
	blue: { tint: '#ddf4ff', border: '#b6e3ff' },
	purple: { tint: '#f5ecff', border: '#e0cffc' }
};

// A progress bar shows the stages from the left in this order, furthest along
// first, so the done part always starts the bar.
const barOrder: readonly Column[] = [...columns].reverse();

// How a count of tickets in each stage is said: "2 done", "1 in backlog".
const countWords: Record<Column, string> = {
	done: 'done',
	in_progress: 'in progress',
	todo: 'to do',
	backlog: 'in backlog'
};

interface StageCount {
	stage: Column;
	count: number;
}

// The tickets in each stage, from `counts` by stage, in bar order, leaving
// out the stages that have none.
export function stageCounts(counts: Record<Column, number>): StageCount[] {
	return barOrder
		.map((stage) => ({ stage, count: counts[stage] }))
		.filter(({ count }) => count > 0);
}

// Gives how many tickets `counts` holds in all.
export function stageTotal(counts: Record<Column, number>): number {
	return columns.reduce((sum, stage) => sum + counts[stage], 0);
}

// The counts in words, such as "2 done, 1 in progress, 1 to do".
export function countsText(counts: StageCount[]): string {
	return counts.map(({ stage, count }) => `${count} ${countWords[stage]}`).join(', ');
}
