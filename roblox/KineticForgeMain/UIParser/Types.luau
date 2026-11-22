export type Node = {
	uniqueId: string,
	classname: string,
	tag: string,
	attributes: { [string]: any },
	eventHandlers: { [string]: string },
	childIds: { string },
	innerText: string,
	textBlob: { string },
	parentId: string?,
	element: GuiObject?,
	order: number?,
	level: number?,
	connections: { [string]: RBXScriptConnection },
	-- Set by custom elements; runs at the end of rendering, once attributes, styles and text are applied
	render: ((node: Node, object: GuiObject, document: Document?) -> ())?,
	-- Child elements sit inline in the text, at the point they're written (icon-textlabel and
	-- icon-textbutton). The parser leaves a marker in textBlob where each one goes
	inlineChildren: boolean?,
}

export type TokenType = "TagOpen" | "TagClose" | "TagSelfClose" | "Text" | "Comment" | "EOF"

export type Token = {
	type: TokenType,
	tag: string?,
	value: string?,
	attributes: string?,
	position: number
}

export type Pointers = {
	Class: { [string]: { string } },
	Id: { [string]: string },
}

export type Document = {
	Destroying: BindableEvent,
	Nodes: { [string]: Node },
	Pointers: Pointers,
	NodeCount: number,
	Functions: {
		[string]: (...any) -> ...any
	},
	-- The sheet linked to the rendered page, if any. Attributes like width and height add
	-- per-element rules to it so they win over class styles
	StyleSheet: StyleSheet?,
}

export type NodeData = {
	tag: string, 
	childIds: { string }?, 
	attributes: { [string]: any }?, 
	eventHandlers: { [string]: InjectableFunction }?,
	innerText: string? 
}

export type DocumentSource = {
	markup: string,
	functions: {
		[string]: InjectableFunction
	},
	styles: StyleSheet?
}

export type InjectableFunction = (object: Node, document: Document?, ...any?) -> ()

return nil