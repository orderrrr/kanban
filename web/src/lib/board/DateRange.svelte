<script lang="ts">
	import type { Schedule } from '../types';
	import { displayDate } from './dates';

	interface Props {
		// A real schedule: a caller shows nothing for a ticket that has none.
		schedule: NonNullable<Schedule>;
	}

	let { schedule }: Props = $props();
</script>

<span class="date-range">{displayDate(schedule.start)} to {displayDate(schedule.due)}</span>
