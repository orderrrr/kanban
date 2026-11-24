<!-- On a narrow screen the board shows one stage at a time; these tabs choose
	it. They follow the tabs pattern: one tab in the Tab order, the arrow keys,
	Home and End move between them, and moving chooses. -->
<script lang="ts">
	import { tick } from 'svelte';
	import type { Column } from '../types';
	import { columns, columnTitles } from '../types';

	interface Props {
		// This gives the number of tickets in each stage.
		counts: Record<Column, number>;
		chosen: Column;
		// This gives the stage a carried card would go to when it is over a tab, or null.
		dropStage: Column | null;
		onChoose: (stage: Column) => void;
	}

	let { counts, chosen, dropStage, onChoose }: Props = $props();

	let list = $state<HTMLElement | null>(null);

	// The stage a key moves to from the chosen one, or null for any other key.
	function stageFor(key: string): Column | null {
		const at = columns.indexOf(chosen);
		switch (key) {
			case 'ArrowLeft':
				return columns[(at + columns.length - 1) % columns.length] ?? null;
			case 'ArrowRight':
				return columns[(at + 1) % columns.length] ?? null;
			case 'Home':
				return columns[0] ?? null;
			case 'End':
				return columns[columns.length - 1] ?? null;
			default:
				return null;
		}
	}

	async function moveOnKey(event: KeyboardEvent): Promise<void> {
		const next = stageFor(event.key);
		if (next === null) return;
		event.preventDefault();
		onChoose(next);
		// Focus follows the choice once the chosen tab is marked.
		await tick();
		list?.querySelector<HTMLElement>(`#stage-tab-${next}`)?.focus();
	}
</script>

<div
	class="tabs"
	role="tablist"
	aria-label="Stages"
	style:--stage-count={columns.length}
	bind:this={list}
>
	{#each columns as stage (stage)}
		<button
			type="button"
			role="tab"
			id="stage-tab-{stage}"
			aria-selected={stage === chosen}
			aria-controls="stage-panel"
			tabindex={stage === chosen ? 0 : -1}
			data-drop={stage === dropStage ? '' : undefined}
			onclick={() => onChoose(stage)}
			onkeydown={moveOnKey}
		>
			<span class="name">{columnTitles[stage]}</span>
			<span class="count">{counts[stage]}</span>
		</button>
	{/each}
</div>

<style>
	.tabs {
		display: grid;
		grid-template-columns: repeat(var(--stage-count), minmax(0, 1fr));
		background: #fff;
		border-bottom: 1px solid #d8dee4;
	}

	/* Each tab is a 48px target, its count under its name. */
	button {
		display: flex;
		flex-direction: column;
		align-items: center;
		justify-content: center;
		gap: 2px;
		min-height: 48px;
		padding: 0;
		border: none;
		border-bottom: 2px solid transparent;
		background: none;
		font: inherit;
		font-size: 12px;
		color: #1f2328;
		cursor: pointer;
	}

	[aria-selected='true'] {
		border-bottom-color: #1f2328;
		font-weight: 600;
	}

	/* The tab a carried card would go to shows it. */
	[data-drop] {
		background: #ddf4ff;
		box-shadow: inset 0 0 0 2px #0969da;
	}

	.count {
		color: #59636e;
	}
</style>
