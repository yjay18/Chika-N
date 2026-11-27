// Adapted from aidoku-rs (MIT), Copyright (c) 2022-2025 Skittyblock.
use ego_tree::{NodeId, NodeRef, iter::Edge};
use scraper::{CaseSensitivity, ElementRef, Html, Node, Selector};
use std::{cell::RefCell, ops::Deref, rc::Rc};
use url::Url;

/// Appends `text` with each whitespace run (NBSP included) collapsed to one space and zero-width
/// characters dropped, as jsoup's appendNormalisedWhitespace does.
fn push_normalised(out: &mut String, text: &str) {
    let mut last_space = out.is_empty() || out.ends_with(' ');
    for c in text.chars() {
        if matches!(c, ' ' | '\t' | '\n' | '\r' | '\u{0C}' | '\u{A0}') {
            if !last_space {
                out.push(' ');
                last_space = true;
            }
        } else if !matches!(c, '\u{200B}' | '\u{AD}') {
            out.push(c);
            last_space = false;
        }
    }
}

fn space(out: &mut String) {
    if !out.is_empty() && !out.ends_with(' ') {
        out.push(' ');
    }
}

/// Script and style contents are data, not text, to jsoup.
fn in_raw_text(node: NodeRef<'_, Node>) -> bool {
    node.parent()
        .and_then(|parent| {
            parent
                .value()
                .as_element()
                .map(|element| matches!(element.name(), "script" | "style"))
        })
        .unwrap_or(false)
}

/// jsoup's block tags: their edges separate words in `text()`.
fn is_block(name: &str) -> bool {
    matches!(
        name,
        "html"
            | "body"
            | "address"
            | "article"
            | "aside"
            | "blockquote"
            | "center"
            | "dd"
            | "details"
            | "dir"
            | "div"
            | "dl"
            | "dt"
            | "fieldset"
            | "figcaption"
            | "figure"
            | "footer"
            | "form"
            | "h1"
            | "h2"
            | "h3"
            | "h4"
            | "h5"
            | "h6"
            | "header"
            | "hgroup"
            | "hr"
            | "li"
            | "main"
            | "menu"
            | "nav"
            | "ol"
            | "p"
            | "pre"
            | "section"
            | "summary"
            | "table"
            | "caption"
            | "thead"
            | "tbody"
            | "tfoot"
            | "tr"
            | "th"
            | "td"
            | "ul"
    )
}

#[cfg(test)]
mod text_tests {
    use super::*;

    fn element(html: &str) -> HtmlElement {
        let html = Html::parse_fragment(html);
        let id = html.root_element().first_child().unwrap().id();
        HtmlElement(HtmlNode {
            html: Rc::new(RefCell::new(html)),
            base_uri: None,
            id,
        })
    }

    #[test]
    fn data_and_mutations() {
        let document = HtmlDocument::parse_fragment(
            "<div>one<script> x < y </script><!--comment--><style>a {}</style></div>",
            None,
        );
        let selector = Selector::parse("div").unwrap();
        let element = document.select(&selector).0.remove(0);
        let alias = element.clone();
        assert_eq!(element.data().unwrap(), " x < y commenta {}");
        element.set_text("<literal>");
        assert_eq!(alias.text(true).unwrap(), "<literal>");
        assert_eq!(alias.html().unwrap(), "&lt;literal&gt;");
        element.remove();
        assert!(document.select(&selector).0.is_empty());
        assert!(alias.parent().is_none());
    }

    #[test]
    fn text_matches_jsoup() {
        let card = element("<a>\n  <span class=badge>Official</span>\n      One&nbsp;Piece\n</a>");
        assert_eq!(card.text(true).unwrap(), "Official One Piece");
        let blocks = element(
            "<div><p>Hello<b>there</b></p><p>now</p>line<br>break<script>x()</script></div>",
        );
        assert_eq!(blocks.text(true).unwrap(), "Hellothere now line break");
        assert_eq!(
            element("<p>Hello <b>there</b>  now!</p>")
                .own_text()
                .unwrap(),
            "Hello now!"
        );
    }
}

#[derive(Debug, Clone)]
pub struct HtmlDocument {
    pub html: Rc<RefCell<Html>>,
    pub base_uri: Option<Rc<Url>>,
}

#[derive(Debug, Clone)]
pub struct HtmlElement(pub HtmlNode);

#[derive(Debug, Clone)]
pub struct HtmlNode {
    pub html: Rc<RefCell<Html>>,
    pub base_uri: Option<Rc<Url>>,
    pub id: NodeId,
}

#[derive(Debug, Clone)]
pub struct HtmlElementList(pub Vec<HtmlElement>);

impl HtmlDocument {
    pub fn parse(html: &str, base_uri: Option<&str>) -> Self {
        let html = Html::parse_document(html);
        let base_uri = base_uri.and_then(|s| Url::parse(s).ok()).map(Rc::new);
        Self {
            html: Rc::new(RefCell::new(html)),
            base_uri,
        }
    }

    pub fn parse_fragment(html: &str, base_uri: Option<&str>) -> Self {
        let html = Html::parse_fragment(html);
        let base_uri = base_uri.and_then(|s| Url::parse(s).ok()).map(Rc::new);
        Self {
            html: Rc::new(RefCell::new(html)),
            base_uri,
        }
    }

    pub fn select(&self, selector: &Selector) -> HtmlElementList {
        let html = self.html.borrow();
        let elements: Vec<HtmlElement> = html
            .tree
            .root()
            .descendants()
            .filter_map(ElementRef::wrap)
            .filter(|element| selector.matches(element))
            .map(|element| {
                HtmlElement(HtmlNode {
                    html: self.html.clone(),
                    base_uri: self.base_uri.clone(),
                    id: element.id(),
                })
            })
            .collect();

        HtmlElementList(elements)
    }
}

impl HtmlNode {
    pub fn is_element(&self) -> bool {
        let html = self.html.borrow();
        let Some(node) = html.tree.get(self.id) else {
            return false;
        };
        node.value().is_element()
    }

    pub fn is_document(&self) -> bool {
        let html = self.html.borrow();
        let Some(node) = html.tree.get(self.id) else {
            return false;
        };
        node.value().is_document()
    }

    pub fn is_text(&self) -> bool {
        let html = self.html.borrow();
        let Some(node) = html.tree.get(self.id) else {
            return false;
        };
        node.value().is_text()
    }

    pub fn is_comment(&self) -> bool {
        let html = self.html.borrow();
        let Some(node) = html.tree.get(self.id) else {
            return false;
        };
        node.value().is_comment()
    }

    pub fn child_nodes(&self) -> Option<Vec<HtmlNode>> {
        let html = self.html.borrow();
        let node = html.tree.get(self.id)?;
        Some(
            node.children()
                .map(|node| self.child_node(node.id()))
                .collect::<Vec<HtmlNode>>(),
        )
    }

    pub fn parent(&self) -> Option<HtmlNode> {
        let html = self.html.borrow();
        let node = html.tree.get(self.id)?;
        node.parent().map(|node| self.child_node(node.id()))
    }

    pub fn siblings(&self) -> Option<Vec<HtmlNode>> {
        let html = self.html.borrow();
        let node = html.tree.get(self.id)?;
        Some(
            node.next_siblings()
                .map(|node| self.child_node(node.id()))
                .collect::<Vec<HtmlNode>>(),
        )
    }

    pub fn next_sibling(&self) -> Option<HtmlNode> {
        let html = self.html.borrow();
        let node = html.tree.get(self.id)?;
        node.next_sibling().map(|node| self.child_node(node.id()))
    }

    pub fn prev_sibling(&self) -> Option<HtmlNode> {
        let html = self.html.borrow();
        let node = html.tree.get(self.id)?;
        node.prev_sibling().map(|node| self.child_node(node.id()))
    }

    pub fn text(&self) -> Option<String> {
        let html = self.html.borrow();
        let node = html.tree.get(self.id)?;
        node.value().as_text().map(|text| text.deref().into())
    }

    fn child_node(&self, id: NodeId) -> HtmlNode {
        HtmlNode {
            html: self.html.clone(),
            base_uri: self.base_uri.clone(),
            id,
        }
    }
}

impl HtmlElement {
    pub fn select(&self, selector: &Selector) -> Option<HtmlElementList> {
        let html = self.0.html.borrow();
        let node = html.tree.get(self.0.id)?;
        let element = ElementRef::wrap(node)?;

        let elements: Vec<HtmlElement> = select_with_root(element, selector)
            .map(|element| self.child(element.id()))
            .collect();

        Some(HtmlElementList(elements))
    }

    pub fn select_first(&self, selector: &Selector) -> Option<HtmlElement> {
        let html = self.0.html.borrow();
        let node = html.tree.get(self.0.id)?;
        let element = ElementRef::wrap(node)?;

        select_with_root(element, selector)
            .next()
            .map(|element| self.child(element.id()))
    }

    pub fn attr(&self, name: &str) -> Option<String> {
        let has_abs_prefix = name.starts_with("abs:");
        let name = if has_abs_prefix { &name[4..] } else { name };
        let html = self.0.html.borrow();
        let node = html.tree.get(self.0.id)?;
        let element = ElementRef::wrap(node)?;
        let attr = element.attr(name).map(|value| value.to_string());
        if has_abs_prefix {
            if let Some(base_uri) = self.0.base_uri.as_ref() {
                attr.as_ref()
                    // if the attribute is already a url, return it
                    .and_then(|value| Url::parse(value).ok())
                    .map(|url| url.to_string())
                    .or_else(|| {
                        // otherwise, try to join it with the base uri
                        attr.as_ref()
                            .and_then(|value| base_uri.join(value.as_str()).ok())
                            .map(|value| value.to_string())
                    })
            } else {
                attr
            }
        } else {
            attr
        }
    }

    /// `trimmed` is jsoup's `text()`, which add-ons are written against: whitespace runs collapse to one
    /// space, block elements and `<br>` separate words, script/style are skipped. Untrimmed is the raw text.
    pub fn text(&self, trimmed: bool) -> Option<String> {
        let html = self.0.html.borrow();
        let root = ElementRef::wrap(html.tree.get(self.0.id)?)?;
        if !trimmed {
            return Some(root.text().collect());
        }
        let mut out = String::new();
        for edge in root.traverse() {
            match edge {
                Edge::Open(node) => match node.value() {
                    Node::Text(text) if !in_raw_text(node) => push_normalised(&mut out, text),
                    Node::Element(element)
                        if (is_block(element.name()) || element.name() == "br")
                            && !out.is_empty() =>
                    {
                        space(&mut out)
                    }
                    _ => {}
                },
                Edge::Close(node) => {
                    // A block followed by inline content ends a word too.
                    let inline_next = node.next_sibling().is_some_and(|next| match next.value() {
                        Node::Text(_) => true,
                        Node::Element(element) => !is_block(element.name()),
                        _ => false,
                    });
                    if node
                        .value()
                        .as_element()
                        .is_some_and(|element| is_block(element.name()))
                        && inline_next
                    {
                        space(&mut out)
                    }
                }
            }
        }
        Some(out.trim().to_string())
    }

    pub fn data(&self) -> Option<String> {
        let html = self.0.html.borrow();
        let root = html.tree.get(self.0.id)?;
        let mut output = String::new();
        for node in root.descendants() {
            match node.value() {
                Node::Text(text) if in_raw_text(node) => output.push_str(text),
                Node::Comment(comment) => output.push_str(comment),
                _ => {}
            }
        }
        Some(output)
    }

    pub fn set_text(&self, text: &str) {
        let mut html = self.0.html.borrow_mut();
        let mut node = html.tree.get_mut(self.0.id).unwrap();
        while let Some(mut child) = node.first_child() {
            child.detach();
        }
        node.append(Node::Text(scraper::node::Text { text: text.into() }));
    }

    pub fn remove(&self) {
        self.0
            .html
            .borrow_mut()
            .tree
            .get_mut(self.0.id)
            .unwrap()
            .detach();
    }

    pub fn html(&self) -> Option<String> {
        let html = self.0.html.borrow();
        let node = html.tree.get(self.0.id)?;
        let element = ElementRef::wrap(node)?;
        Some(element.inner_html())
    }

    pub fn outer_html(&self) -> Option<String> {
        let html = self.0.html.borrow();
        let node = html.tree.get(self.0.id)?;
        let element = ElementRef::wrap(node)?;
        Some(element.html())
    }

    pub fn parent(&self) -> Option<HtmlElement> {
        let html = self.0.html.borrow();
        let node = html.tree.get(self.0.id)?;
        let element = ElementRef::wrap(node)?;
        element.parent().map(|element| self.child(element.id()))
    }

    pub fn children(&self) -> Option<HtmlElementList> {
        let html = self.0.html.borrow();
        let node = html.tree.get(self.0.id)?;
        let element = ElementRef::wrap(node)?;
        Some(HtmlElementList(
            element
                .child_elements()
                .map(|element| self.child(element.id()))
                .collect::<Vec<HtmlElement>>(),
        ))
    }

    pub fn siblings(&self) -> Option<HtmlElementList> {
        let html = self.0.html.borrow();
        let node = html.tree.get(self.0.id)?;
        let element = ElementRef::wrap(node)?;
        Some(HtmlElementList(
            element
                .next_siblings()
                .map(|element| self.child(element.id()))
                .collect::<Vec<HtmlElement>>(),
        ))
    }

    pub fn next_sibling(&self) -> Option<HtmlElement> {
        let html = self.0.html.borrow();
        let node = html.tree.get(self.0.id)?;
        let element = ElementRef::wrap(node)?;
        element
            .next_sibling()
            .map(|element| self.child(element.id()))
    }

    pub fn prev_sibling(&self) -> Option<HtmlElement> {
        let html = self.0.html.borrow();
        let node = html.tree.get(self.0.id)?;
        let element = ElementRef::wrap(node)?;
        element
            .prev_sibling()
            .map(|element| self.child(element.id()))
    }

    /// jsoup's `ownText()`: only this element's own text nodes, normalised, `<br>` as a space.
    pub fn own_text(&self) -> Option<String> {
        let html = self.0.html.borrow();
        let element = ElementRef::wrap(html.tree.get(self.0.id)?)?;
        let mut out = String::new();
        for child in element.children() {
            match child.value() {
                Node::Text(text) => push_normalised(&mut out, text),
                Node::Element(element) if element.name() == "br" => space(&mut out),
                _ => {}
            }
        }
        Some(out.trim().to_string())
    }

    pub fn id(&self) -> Option<String> {
        let html = self.0.html.borrow();
        let node = html.tree.get(self.0.id)?;
        let element = ElementRef::wrap(node)?;
        element.value().id().map(|s| s.to_string())
    }

    pub fn tag_name(&self) -> Option<String> {
        let html = self.0.html.borrow();
        let node = html.tree.get(self.0.id)?;
        let element = ElementRef::wrap(node)?;
        Some(element.value().name().to_string())
    }

    pub fn class_name(&self) -> Option<String> {
        let html = self.0.html.borrow();
        let node = html.tree.get(self.0.id)?;
        let element = ElementRef::wrap(node)?;
        Some(element.value().classes().collect::<Vec<&str>>().join(" "))
    }

    pub fn has_class(&self, class: &str) -> bool {
        let html = self.0.html.borrow();
        let Some(node) = html.tree.get(self.0.id) else {
            return false;
        };
        let Some(element) = ElementRef::wrap(node) else {
            return false;
        };
        element
            .value()
            .has_class(class, CaseSensitivity::AsciiCaseInsensitive)
    }

    pub fn has_attr(&self, name: &str) -> bool {
        let html = self.0.html.borrow();
        let Some(node) = html.tree.get(self.0.id) else {
            return false;
        };
        let Some(element) = ElementRef::wrap(node) else {
            return false;
        };
        element.value().attrs().any(|(k, _)| k == name)
    }

    fn child(&self, id: NodeId) -> HtmlElement {
        HtmlElement(self.child_node(id))
    }

    fn child_node(&self, id: NodeId) -> HtmlNode {
        HtmlNode {
            html: self.0.html.clone(),
            base_uri: self.0.base_uri.clone(),
            id,
        }
    }
}

pub enum ConversionError {
    NotElement,
}

impl TryFrom<HtmlNode> for HtmlElement {
    type Error = ConversionError;

    fn try_from(value: HtmlNode) -> Result<Self, Self::Error> {
        if value.is_element() {
            Ok(Self(value))
        } else {
            Err(ConversionError::NotElement)
        }
    }
}

impl HtmlElementList {
    pub fn select(&self, selector: &Selector) -> Option<HtmlElementList> {
        let elements: Vec<HtmlElement> = self
            .0
            .iter()
            .filter_map(|element| element.select(selector).map(|e| e.0))
            .flatten()
            .collect();
        Some(HtmlElementList(elements))
    }

    pub fn select_first(&self, selector: &Selector) -> Option<HtmlElement> {
        self.0
            .iter()
            .filter_map(|element| element.select(selector).map(|e| e.0))
            .flatten()
            .next()
    }

    pub fn attr(&self, name: &str) -> Option<String> {
        self.0
            .iter()
            .filter_map(|element| element.attr(name))
            .next()
    }

    pub fn text(&self, trimmed: bool) -> Option<String> {
        Some(
            self.0
                .iter()
                .filter_map(|element| element.text(trimmed))
                .collect::<Vec<String>>()
                .join(" "),
        )
    }

    pub fn html(&self) -> Option<String> {
        Some(
            self.0
                .iter()
                .filter_map(|element| element.html())
                .collect::<Vec<String>>()
                .join("\n"),
        )
    }

    pub fn outer_html(&self) -> Option<String> {
        Some(
            self.0
                .iter()
                .filter_map(|element| element.outer_html())
                .collect::<Vec<String>>()
                .join("\n"),
        )
    }
}

fn select_with_root<'a, 'b>(
    element: ElementRef<'a>,
    selector: &'b Selector,
) -> impl Iterator<Item = ElementRef<'a>> + use<'a, 'b> {
    selector
        .matches(&element)
        .then_some(element)
        .into_iter()
        .chain(element.select(selector))
}
