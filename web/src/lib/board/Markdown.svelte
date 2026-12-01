<!-- Draws text written in Markdown's subset (`markdown.ts`) as page elements.
	It never inserts HTML, so text from the server can only show as text. -->
<script lang="ts">
	import type { Inline, List } from './markdown';
	import { parseMarkdown } from './markdown';

	interface Props {
		text: string;
		// The page's heading level for a `#` heading, so the text's headings
		// sit under the heading it is shown beneath (Web 5.1).
		topHeading: 2 | 3;
	}

	let { text, topHeading }: Props = $props();

	const blocks = $derived(parseMarkdown(text));

	// The text's shallowest heading level, which takes `topHeading`, so a text
	// that starts at `##` skips no level of the page's outline.
	const shallowest = $derived(
		Math.min(3, ...blocks.map((block) => (block.kind === 'heading' ? block.level : 3)))
	);

	// Gives the page's heading element for a Markdown heading of `level`.
	function headingTag(level: 1 | 2 | 3): string {
		return `h${topHeading + level - shallowest}`;
	}
</script>

{#snippet inlines(parts: Inline[])}
	{#each parts as part, index (index)}
		{#if part.kind === 'text'}{part.text}{:else if part.kind === 'bold'}<strong
				>{@render inlines(part.children)}</strong
			>{:else if part.kind === 'italic'}<em>{@render inlines(part.children)}</em
			>{:else if part.kind === 'code'}<code>{part.text}</code>{:else}<a
				href={part.href}
				target="_blank"
				rel="noopener noreferrer">{@render inlines(part.children)}</a
			>{/if}
	{/each}
{/snippet}

{#snippet lines(parts: Inline[][])}
	{#each parts as line, lineIndex (lineIndex)}{#if lineIndex > 0}<br />{/if}{@render inlines(
			line
		)}{/each}
{/snippet}

{#snippet list(shown: List)}
	{#if shown.ordered}
		<ol start={shown.start}>
			{#each shown.items as item, itemIndex (itemIndex)}<li>
					{@render lines(item.lines)}{#if item.subList !== null}{@render list(item.subList)}{/if}
				</li>{/each}
		</ol>
	{:else}
		<ul>
			{#each shown.items as item, itemIndex (itemIndex)}<li>
					{@render lines(item.lines)}{#if item.subList !== null}{@render list(item.subList)}{/if}
				</li>{/each}
		</ul>
	{/if}
{/snippet}

<div class="markdown">
	{#each blocks as block, index (index)}
		{#if block.kind === 'paragraph'}
			<p>{@render lines(block.lines)}</p>
		{:else if block.kind === 'heading'}
			<svelte:element this={headingTag(block.level)}
				>{@render inlines(block.children)}</svelte:element
			>
		{:else if block.kind === 'list'}
			{@render list(block)}
		{:else}
			<pre><code>{block.text}</code></pre>
		{/if}
	{/each}
</div>

<style>
	.markdown {
		font-size: 14px;
		line-height: 1.55;
		overflow-wrap: anywhere;
	}

	.markdown :global(p),
	.markdown :global(ul),
	.markdown :global(ol),
	.markdown :global(pre) {
		margin: 0 0 10px;
	}

	.markdown :global(:is(h2, h3, h4, h5)) {
		font-size: 15px;
		margin: 14px 0 6px;
	}

	/* The text starts at the top of its box, even with a heading first. */
	.markdown > :global(:first-child) {
		margin-top: 0;
	}

	.markdown :global(:is(ul, ol)) {
		padding-left: 20px;
	}

	/* A list inside an item sits close under it, not a paragraph's gap away. */
	.markdown :global(li > :is(ul, ol)) {
		margin: 0;
	}

	.markdown :global(code) {
		font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
		font-size: 12px;
		background: #eaeef2;
		border-radius: 4px;
		padding: 1px 4px;
	}

	/* A long line wraps, as a sideways scroll bar is hidden until used, so the
	   rest of the line would not show. It breaks anywhere, by the
	   `overflow-wrap` the block takes from `.markdown`; leading spaces stay. */
	.markdown :global(pre) {
		white-space: pre-wrap;
		background: #eaeef2;
		border-radius: 6px;
		padding: 8px 10px;
	}

	.markdown :global(pre code) {
		padding: 0;
	}

	.markdown :global(a) {
		color: var(--link);
	}

	.markdown :global(a:hover) {
		color: #0550ae;
	}

	.markdown > :global(:last-child) {
		margin-bottom: 0;
	}
</style>
