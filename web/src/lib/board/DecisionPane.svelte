<!-- The decisions pane shows the decisions on its scope in two tabs, Open and
	Decided, each with its count. An open decision shows its question and its
	options, the recommended one marked; a decided one shows its answer, who
	decided it and when, and its note. The next page comes when the last loaded
	decision shows. -->
<script lang="ts">
	import type { Answer, Decision, DecisionOption, DecisionState, DecisionTab } from '../types';
	import { answerCharsMax, decisionTabs, trimText } from '../types';
	import { tick } from 'svelte';
	import type { DecisionPaneState } from './decisions';
	import { displayTime } from './dates';
	import { fitToText } from './text-box';
	import { whenShown } from './when-shown';

	interface Props {
		pane: DecisionPaneState;
		onTab: (tab: DecisionTab) => void;
		// Asks for the shown tab's next page, when there is one.
		onMore: () => void;
		onClose: () => void;
		// Decides an open decision as the operator. It gives what to say when
		// the decide is refused or fails, or null once it is saved and the pane
		// has been read again.
		onDecide: (decision: Decision, answer: Answer) => Promise<string | null>;
		// Opens a decided decision again. It gives what to say when the reopen
		// is refused or fails, or null once it is saved and the pane has been
		// read again.
		onReopen: (decision: Decision) => Promise<string | null>;
	}

	let { pane, onTab, onMore, onClose, onDecide, onReopen }: Props = $props();

	// It holds the ID of the decision being decided or reopened now, so a
	// second press changes nothing.
	let changing = $state<string | null>(null);
	// It holds what the last refused or failed decide or reopen said, shown
	// under its decision while the decision is still open or still decided as
	// it was then; once the decision has moved tabs, the words no longer hold.
	let refusal = $state<{ id: string; open: boolean; text: string } | null>(null);
	// It holds the text typed in each decision's Other box, keyed by decision ID.
	let others = $state<Record<string, string>>({});

	// Runs `run` on `decision`, one change at a time, and shows what it
	// says when it is refused or fails. It gives true when the change is saved.
	async function change(decision: Decision, run: () => Promise<string | null>): Promise<boolean> {
		if (changing !== null) return false;
		changing = decision.id;
		refusal = null;
		const said = await run();
		changing = null;
		if (said === null) return true;
		refusal = { id: decision.id, open: decision.state.open, text: said };
		return false;
	}

	async function decide(decision: Decision, answer: Answer): Promise<void> {
		if (!(await change(decision, () => onDecide(decision, answer)))) return;
		// The read again has landed, so the decision has left Open; its Other text goes.
		const { [decision.id]: _sent, ...kept } = others;
		others = kept;
	}

	// Sends the Other box's text as the answer, when it has any.
	function decideOther(decision: Decision): void {
		const text = others[decision.id] ?? '';
		if (trimText(text) === '') return;
		void decide(decision, { other: text });
	}

	// Cmd or Ctrl with Enter sends the Other answer; plain Enter is a new line.
	function onOtherKey(event: KeyboardEvent, decision: Decision): void {
		if (event.key !== 'Enter' || !(event.metaKey || event.ctrlKey)) return;
		event.preventDefault();
		decideOther(decision);
	}

	// It is a decided decision's state.
	type Decided = Extract<DecisionState, { open: false }>;

	const list = $derived(pane.lists[pane.tab]);
	const title = $derived(
		pane.scope.of === 'card'
			? `Decisions · ${pane.scope.ticketName} ${pane.scope.ticketId}`
			: 'Decisions'
	);
	let body = $state<HTMLElement | null>(null);

	// When the last loaded decision scrolls into view, the pane asks for the
	// next page.
	$effect(() => {
		const last = list?.decisions.at(-1);
		if (list === null || list.next === null || body === null || last === undefined) return;
		const watched = body.querySelector(`[data-decision="${last.id}"]`);
		if (watched === null) return;
		return whenShown(watched, body, onMore);
	});

	// Gives the words for a decided decision's answer.
	// `isDecision` has checked the answer's option is one of `options`.
	function answerText(state: Decided, options: DecisionOption[]): string {
		const answer = state.answer;
		if ('other' in answer) return `Other: ${answer.other}`;
		return options[answer.option]?.label ?? '';
	}

	// Gives who decided a decided decision, in words.
	function deciderText(state: Decided): string {
		return 'agent' in state.decidedBy ? `agent (${state.decidedBy.agent})` : 'operator';
	}

	// The left and right arrows move to the other tab and show it, as a tab
	// list does; only the shown tab is in the Tab order.
	async function moveTab(event: KeyboardEvent): Promise<void> {
		if (event.key !== 'ArrowLeft' && event.key !== 'ArrowRight') return;
		event.preventDefault();
		const at = decisionTabs.indexOf(pane.tab);
		const step = event.key === 'ArrowRight' ? 1 : -1;
		const tab = decisionTabs[(at + step + decisionTabs.length) % decisionTabs.length];
		if (tab === undefined) return;
		onTab(tab);
		await tick();
		document.getElementById(`decisions-tab-${tab}`)?.focus();
	}

	// It gives each tab's name on screen.
	const tabNames: Record<DecisionTab, string> = { open: 'Open', decided: 'Decided' };
</script>

<div class="decisions">
	<div class="top">
		<h2 id="decisions-title">{title}</h2>
		<button type="button" class="close" aria-label="Close decisions" title="Close" onclick={onClose}
			>×</button
		>
	</div>
	<div class="tabs" role="tablist" aria-label="Decision lists">
		{#each decisionTabs as tab (tab)}
			<button
				type="button"
				role="tab"
				id="decisions-tab-{tab}"
				aria-selected={pane.tab === tab}
				aria-controls="decisions-list"
				tabindex={pane.tab === tab ? 0 : -1}
				onclick={() => onTab(tab)}
				onkeydown={moveTab}
			>
				{tabNames[tab]}
				{#if pane.counts !== null}<span class="count">{pane.counts[tab]}</span>{/if}
			</button>
		{/each}
	</div>
	<div
		class="body"
		id="decisions-list"
		role="tabpanel"
		aria-labelledby="decisions-tab-{pane.tab}"
		bind:this={body}
	>
		{#if list !== null && list.decisions.length === 0}
			<p class="empty">
				{pane.tab === 'open' ? 'Nothing is waiting on you.' : 'Nothing is decided yet.'}
			</p>
		{/if}
		{#each list?.decisions ?? [] as decision (decision.id)}
			<article
				class="decision"
				class:decided={!decision.state.open}
				data-decision={decision.id}
				aria-labelledby="question-{decision.id}"
			>
				<div class="asked">
					<p class="meta">
						on <a href="#{decision.ticketId}">{decision.ticketName}</a>
						{decision.ticketId}
						{#if decision.state.open}
							· asked by {decision.askedBy} ·
							<time datetime={decision.askedAt}>{displayTime(decision.askedAt)}</time>
						{/if}
					</p>
					<h3 id="question-{decision.id}">{decision.question}</h3>
				</div>
				{#if decision.state.open}
					<ul class="options" aria-label="Options">
						{#each decision.options as option, index (option.label)}
							<li>
								<button
									type="button"
									class="option"
									class:recommended={option.recommended}
									disabled={changing !== null}
									onclick={() => decide(decision, { option: index })}
								>
									<span class="label">
										<span class="name">{option.label}</span>
										{#if option.recommended}<span class="tag">Recommended</span>{/if}
									</span>
									<span class="cost">{option.cost}</span>
								</button>
							</li>
						{/each}
					</ul>
					<div class="other">
						<label>
							<span class="visually-hidden">Other answer</span>
							<textarea
								rows="1"
								maxlength={answerCharsMax}
								placeholder="Other: write an answer"
								title="Cmd or Ctrl and Enter uses it"
								value={others[decision.id] ?? ''}
								oninput={(event) => {
									others[decision.id] = event.currentTarget.value;
									fitToText(event.currentTarget);
								}}
								onkeydown={(event) => onOtherKey(event, decision)}
								{@attach fitToText}></textarea>
						</label>
						<!-- A button sends the answer as well as Cmd or Ctrl and Enter, so it can be sent
						     from a touch screen's keyboard too; it shows once there is text. -->
						{#if trimText(others[decision.id] ?? '') !== ''}
							<button
								type="button"
								class="use"
								disabled={changing !== null}
								onclick={() => decideOther(decision)}>Use this answer</button
							>
						{/if}
					</div>
				{:else}
					<p class="answer">
						<svg width="14" height="14" viewBox="0 0 16 16" aria-hidden="true">
							<path d="M3 8.5l3 3 7-7" fill="none" stroke="#1a7f37" stroke-width="2" />
						</svg>
						<span>{answerText(decision.state, decision.options)}</span>
					</p>
					<div class="decided-by">
						<p>
							Decided by {deciderText(decision.state)} ·
							<time datetime={decision.state.decidedAt}
								>{displayTime(decision.state.decidedAt)}</time
							>
						</p>
						<button
							type="button"
							class="reopen"
							disabled={changing !== null}
							onclick={() => void change(decision, () => onReopen(decision))}>Reopen</button
						>
					</div>
					{#if decision.state.note !== ''}<p class="note">{decision.state.note}</p>{/if}
				{/if}
				{#if refusal?.id === decision.id && refusal.open === decision.state.open}
					<p class="refusal" role="alert">{refusal.text}</p>
				{/if}
			</article>
		{/each}
	</div>
</div>

<style>
	/* The pane fills its sidebar: the title and the tabs at the top, and the
	   list below, which scrolls on its own. */
	.decisions {
		display: flex;
		flex-direction: column;
		height: 100%;
		min-width: 0;
	}

	.top {
		display: flex;
		align-items: center;
		padding: 14px 16px 0;
	}

	h2 {
		flex: 1;
		margin: 0;
		font-size: 15px;
	}

	.close {
		width: 36px;
		height: 36px;
		padding: 0;
		border: none;
		border-radius: 6px;
		background: none;
		font: inherit;
		font-size: 18px;
		color: #59636e;
		cursor: pointer;
	}

	.close:hover {
		background: #eceef1;
	}

	.tabs {
		display: flex;
		gap: 4px;
		padding: 8px 16px 0;
		border-bottom: 1px solid #d8dee4;
	}

	/* The shown tab is bold and underlined. */
	[role='tab'] {
		min-height: 40px;
		padding: 8px 10px;
		border: none;
		border-bottom: 2px solid transparent;
		background: none;
		font: inherit;
		font-size: 14px;
		color: #1f2328;
		cursor: pointer;
	}

	[role='tab'][aria-selected='true'] {
		border-bottom-color: #1f2328;
		font-weight: 600;
	}

	.count {
		font-weight: 400;
		color: #59636e;
	}

	.body {
		flex: 1;
		min-height: 0;
		overflow: auto;
		display: flex;
		flex-direction: column;
		gap: 14px;
		padding: 14px 16px;
	}

	.empty {
		margin: 0;
		font-size: 14px;
		color: #59636e;
	}

	.decision {
		display: flex;
		flex-direction: column;
		gap: 10px;
		padding: 12px;
		border: 1px solid #d8dee4;
		border-radius: 6px;
	}

	/* A decided decision is quieter: grey, with less space. */
	.decision.decided {
		gap: 6px;
		background: #f6f8fa;
	}

	/* The line about it and its question sit close together. */
	.asked {
		display: flex;
		flex-direction: column;
		gap: 4px;
	}

	.meta {
		margin: 0;
		font-size: 12px;
		color: #59636e;
	}

	.meta a {
		color: #0969da;
		text-decoration: none;
	}

	.meta a:hover {
		text-decoration: underline;
	}

	h3 {
		margin: 0;
		font-size: 15px;
		line-height: 1.4;
		overflow-wrap: anywhere;
	}

	.decided h3 {
		font-size: 14px;
		font-weight: 600;
		color: #59636e;
	}

	.options {
		display: flex;
		flex-direction: column;
		gap: 6px;
		margin: 0;
		padding: 0;
		list-style: none;
	}

	/* An option is a box with its label and its cost; the recommended one is
	   green. */
	.option {
		display: flex;
		flex-direction: column;
		align-items: flex-start;
		gap: 2px;
		width: 100%;
		min-height: 44px;
		box-sizing: border-box;
		padding: 8px 10px;
		border: 1px solid #d0d7de;
		border-radius: 6px;
		background: #ffffff;
		font: inherit;
		color: #1f2328;
		text-align: left;
		cursor: pointer;
	}

	.option:hover {
		border-color: #8c959f;
	}

	.option:disabled {
		cursor: wait;
	}

	/* The Other box has a dashed border that turns solid while typing, and
	   grows with the text up to a limit, then scrolls, as the comment box
	   does. */
	textarea {
		display: block;
		box-sizing: border-box;
		width: 100%;
		max-height: 40dvh;
		padding: 6px 8px;
		border: 1px dashed #8c959f;
		border-radius: 6px;
		background: none;
		font: inherit;
		font-size: 13px;
		color: inherit;
		resize: none;
		overflow-y: auto;
	}

	textarea:focus {
		border-style: solid;
		border-color: #59636e;
		outline: none;
	}

	textarea::placeholder {
		color: #59636e;
	}

	.use {
		display: block;
		margin: 8px 0 0 auto;
		padding: 2px 10px;
		border: 1px solid #8c959f;
		border-radius: 6px;
		background: #fff;
		font: inherit;
		font-size: 13px;
		color: inherit;
		cursor: pointer;
	}

	.use:hover {
		background: #eceef1;
	}

	.refusal {
		margin: 0;
		font-size: 13px;
		color: #cf222e;
	}

	.option.recommended {
		border-color: #1a7f37;
		background: #f0fff4;
	}

	.label {
		display: flex;
		align-items: center;
		gap: 8px;
	}

	.name {
		font-size: 14px;
		font-weight: 600;
		overflow-wrap: anywhere;
	}

	.tag {
		padding: 0 6px;
		border: 1px solid #1a7f37;
		border-radius: 10px;
		font-size: 11px;
		font-weight: 600;
		color: #1a7f37;
	}

	.cost {
		font-size: 12px;
		color: #59636e;
		overflow-wrap: anywhere;
	}

	.answer {
		display: flex;
		align-items: center;
		gap: 8px;
		margin: 0;
		font-size: 14px;
		font-weight: 600;
		overflow-wrap: anywhere;
	}

	.answer svg {
		flex: none;
	}

	.decided-by p,
	.note {
		margin: 0;
		font-size: 12px;
		color: #59636e;
	}

	/* Reopen sits at the end of the "Decided by" line. */
	.decided-by {
		display: flex;
		align-items: center;
		gap: 8px;
	}

	.decided-by p {
		flex: 1;
	}

	.reopen {
		padding: 2px 8px;
		border: 1px solid #d0d7de;
		border-radius: 6px;
		background: #ffffff;
		font: inherit;
		font-size: 12px;
		color: #1f2328;
		cursor: pointer;
	}

	.reopen:hover {
		background: #eceef1;
	}

	.reopen:disabled {
		cursor: wait;
	}

	/* On a touch screen these are a finger's target, as the options are. */
	@media (hover: none) {
		.reopen,
		.use {
			min-height: 44px;
		}
	}

	.note {
		white-space: pre-wrap;
		overflow-wrap: anywhere;
	}
</style>
