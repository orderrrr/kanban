<!-- A moment from the `Api`'s clock, such as when a comment was written,
	shown in local time; the machine-readable time is the same moment. -->
<script lang="ts">
	import { displayTime } from './dates';

	interface Props {
		at: string;
	}

	let { at }: Props = $props();
</script>

<time datetime={at}>{displayTime(at)}</time>

<style>
	/* The time stays on one line in a row; a long name beside it wraps. */
	time {
		flex: none;
	}
</style>
