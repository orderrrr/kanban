<!-- Text with its marked parts drawn as marks: the parts a search matched. -->
<script lang="ts">
	import type { Mark } from '../types';

	interface Props {
		text: string;
		// These are [start, end) in characters (code points), in order.
		marks: Mark[];
	}

	let { text, marks }: Props = $props();

	// The text cut into runs, each marked or not, by characters, so an emoji
	// before a mark does not move it.
	const runs = $derived.by(() => {
		const characters = [...text];
		const cut: { text: string; marked: boolean }[] = [];
		let at = 0;
		for (const [start, end] of marks) {
			if (start > at) cut.push({ text: characters.slice(at, start).join(''), marked: false });
			cut.push({ text: characters.slice(start, end).join(''), marked: true });
			at = end;
		}
		if (at < characters.length) cut.push({ text: characters.slice(at).join(''), marked: false });
		return cut;
	});
</script>

{#each runs as run, index (index)}{#if run.marked}<mark>{run.text}</mark
		>{:else}{run.text}{/if}{/each}

<style>
	mark {
		background: var(--mark);
		color: inherit;
		border-radius: 2px;
	}
</style>
