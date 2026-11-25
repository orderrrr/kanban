<!-- The ticket a comment or a decision was written on, as "on <name> <ID>".
	The name is a link that opens the ticket through the address, as every
	way of opening one does. -->
<script lang="ts">
	interface Props {
		id: string;
		name: string;
	}

	let { id, name }: Props = $props();
</script>

<span class="on">on <a href="#{id}">{name}</a> <span class="id">{id}</span></span>

<style>
	/* A long name wraps rather than push the rest of its line out. */
	.on {
		min-width: 0;
		overflow-wrap: anywhere;
	}

	a {
		color: var(--link);
		text-decoration: none;
	}

	a:hover {
		text-decoration: underline;
	}
</style>
