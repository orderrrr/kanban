// The colours the components share, by what they are for. The layout passes
// them down as custom properties (`--text`, `--text-muted`, `--line`,
// `--danger`, `--link`, `--mark`), so a component's style and a test read the
// same value. The mark is what a search found.
export const pageColours = {
	text: '#1f2328',
	textMuted: '#59636e',
	line: '#d8dee4',
	danger: '#cf222e',
	link: '#0969da',
	mark: '#fff8c5'
} as const;
