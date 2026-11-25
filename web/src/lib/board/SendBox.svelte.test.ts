// @vitest-environment jsdom
import { fireEvent, render, screen } from '@testing-library/svelte';
import { describe, expect, it, vi } from 'vitest';
import SendBoxWithText from './SendBoxWithText.test.svelte';

function renderBox(busy = false) {
	const onSend = vi.fn();
	render(SendBoxWithText, { busy, onSend });
	const box = screen.getByLabelText('Write a note');
	return { box, onSend };
}

describe('a send box', () => {
	it('sends with Cmd or Ctrl and Enter, and not with plain Enter', async () => {
		const { box, onSend } = renderBox();
		await fireEvent.input(box, { target: { value: 'Hello' } });
		await fireEvent.keyDown(box, { key: 'Enter' });
		expect(onSend).not.toHaveBeenCalled();
		await fireEvent.keyDown(box, { key: 'Enter', metaKey: true });
		await fireEvent.keyDown(box, { key: 'Enter', ctrlKey: true });
		expect(onSend.mock.calls).toEqual([['Hello'], ['Hello']]);
	});

	it('shows its button only once there is text, and sends with it', async () => {
		const { box, onSend } = renderBox();
		expect(screen.queryByRole('button', { name: 'Send' })).toBeNull();
		await fireEvent.input(box, { target: { value: '   ' } });
		expect(screen.queryByRole('button', { name: 'Send' })).toBeNull();
		await fireEvent.keyDown(box, { key: 'Enter', metaKey: true });
		expect(onSend).not.toHaveBeenCalled();
		await fireEvent.input(box, { target: { value: 'Hello' } });
		await fireEvent.click(screen.getByRole('button', { name: 'Send' }));
		expect(onSend).toHaveBeenCalledWith('Hello');
	});

	it('sends nothing while a send is under way', async () => {
		const { box, onSend } = renderBox(true);
		await fireEvent.input(box, { target: { value: 'Hello' } });
		expect(screen.getByRole('button', { name: 'Send' }).hasAttribute('disabled')).toBe(true);
		await fireEvent.keyDown(box, { key: 'Enter', metaKey: true });
		expect(onSend).not.toHaveBeenCalled();
	});

	it('holds its text to its limit', () => {
		const { box } = renderBox();
		expect(box.getAttribute('maxlength')).toBe('20');
	});

	it('grows with its text, and shrinks back when its owner clears it', async () => {
		const { box } = renderBox();
		// jsdom lays nothing out, so the text reports its height.
		let textHeight = 96;
		Object.defineProperty(box, 'scrollHeight', { configurable: true, get: () => textHeight });
		await fireEvent.input(box, { target: { value: 'One\nTwo\nThree\nFour' } });
		expect(box.style.height).toBe('96px');
		textHeight = 24;
		await fireEvent.click(screen.getByRole('button', { name: 'Clear' }));
		expect(box.style.height).toBe('24px');
	});
});
