// A small stand-in for the mockup tool's runtime, enough to draw a page once:
// it runs the page's component, then fills its template ({{ }}, sc-if, sc-for).
class DCLogic {
	constructor(props) {
		this.props = props ?? {};
		this.state = {};
	}
	setState() {}
}

function valueOf(expression, scope) {
	const names = Object.keys(scope);
	// eslint-disable-next-line no-new-func
	return new Function(...names, `return (${expression});`)(...names.map((name) => scope[name]));
}

function fill(text, scope) {
	return text.replace(/\{\{\s*([^}]+?)\s*\}\}/g, (_, expression) => {
		const value = valueOf(expression, scope);
		return value === undefined || value === null ? '' : String(value);
	});
}

function render(node, scope) {
	if (node.nodeType === Node.TEXT_NODE) {
		return [document.createTextNode(fill(node.textContent, scope))];
	}
	if (node.nodeType !== Node.ELEMENT_NODE) return [];
	const tag = node.tagName.toLowerCase();
	if (tag === 'sc-if') {
		const shown = valueOf(node.getAttribute('value').replace(/^\{\{|\}\}$/g, ''), scope);
		return shown ? [...node.childNodes].flatMap((child) => render(child, scope)) : [];
	}
	if (tag === 'sc-for') {
		const list = valueOf(node.getAttribute('list').replace(/^\{\{|\}\}$/g, ''), scope) ?? [];
		const as = node.getAttribute('as');
		return list.flatMap((item) =>
			[...node.childNodes].flatMap((child) => render(child, { ...scope, [as]: item }))
		);
	}
	const copy = document.createElementNS(node.namespaceURI, node.tagName);
	for (const attribute of node.attributes) {
		if (/^on[A-Z]/.test(attribute.name) || attribute.name.startsWith('hint-')) continue;
		copy.setAttribute(attribute.name, fill(attribute.value, scope));
	}
	for (const child of node.childNodes) for (const part of render(child, scope)) copy.append(part);
	return [copy];
}

window.addEventListener('DOMContentLoaded', () => {
	const source = document.querySelector('script[type="text/x-dc"]');
	const props = JSON.parse(source.dataset.props ?? '{}');
	const defaults = Object.fromEntries(
		Object.entries(props)
			.filter(([key]) => !key.startsWith('$'))
			.map(([key, spec]) => [key, spec.default])
	);
	// eslint-disable-next-line no-new-func
	const Component = new Function('DCLogic', `${source.textContent}; return Component;`)(DCLogic);
	const component = new Component(defaults);
	const scope = { ...defaults, ...component.renderVals() };
	const root = document.querySelector('x-dc');
	const helmet = root.querySelector('helmet');
	if (helmet) {
		document.head.append(...helmet.childNodes);
		helmet.remove();
	}
	const parts = [...root.childNodes].flatMap((child) => render(child, scope));
	root.replaceWith(...parts);
});
