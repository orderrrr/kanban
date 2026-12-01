// Test-only: presses the open ticket `id`'s Remove button twice, in its
// details, as removing it takes.
import { fireEvent, screen, within } from '@testing-library/svelte';

export async function pressRemoveTwice(id: string): Promise<void> {
	const details = within(screen.getByRole('region', { name: 'Ticket details' }));
	await fireEvent.click(details.getByRole('button', { name: `Remove ${id}` }));
	await fireEvent.click(
		details.getByRole('button', { name: `Remove ${id}? Press again to remove it` })
	);
}
