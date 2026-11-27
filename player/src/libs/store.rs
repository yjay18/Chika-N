// Adapted from aidoku-rs (MIT), Copyright (c) 2022-2025 Skittyblock.
use super::{HtmlDocument, HtmlElement, HtmlElementList, HtmlNode, NetRequest, Rid};
use boa_engine::Context;
use raqote::DrawTarget;
use serde::Serialize;
use std::collections::HashMap;

pub struct ImageData {
    pub data: Vec<u8>,
    pub width: i32,
    pub height: i32,
    pub original: Option<Vec<u8>>,
}

pub enum StoreItem {
    String(String),
    Request(Box<NetRequest>),
    HtmlDocument(HtmlDocument),
    HtmlElement(HtmlElement),
    HtmlNode(HtmlNode),
    HtmlNodeList(Vec<HtmlNode>),
    HtmlElementList(HtmlElementList),
    WebView(crate::host::WebView),
    JsContext(Box<Context>),
    Encoded(Vec<u8>),
    Canvas(Box<DrawTarget>),
    ImageData(ImageData),
}

impl StoreItem {
    pub fn as_request(&mut self) -> Option<&mut NetRequest> {
        if let StoreItem::Request(r) = self {
            Some(r)
        } else {
            None
        }
    }

    pub fn as_html_document(&mut self) -> Option<&mut HtmlDocument> {
        if let StoreItem::HtmlDocument(h) = self {
            Some(h)
        } else {
            None
        }
    }

    pub fn as_html_node(&mut self) -> Option<&mut HtmlNode> {
        if let StoreItem::HtmlNode(h) = self {
            Some(h)
        } else if let StoreItem::HtmlElement(h) = self {
            Some(&mut h.0)
        } else {
            None
        }
    }

    pub fn as_html_element(&mut self) -> Option<&mut HtmlElement> {
        if let StoreItem::HtmlElement(h) = self {
            Some(h)
        } else {
            None
        }
    }

    pub fn as_html_element_list(&mut self) -> Option<&mut HtmlElementList> {
        if let StoreItem::HtmlElementList(h) = self {
            Some(h)
        } else {
            None
        }
    }

    pub fn as_js_context(&mut self) -> Option<&mut Context> {
        if let StoreItem::JsContext(c) = self {
            Some(c)
        } else {
            None
        }
    }

    pub fn as_canvas(&mut self) -> Option<&mut DrawTarget> {
        if let StoreItem::Canvas(c) = self {
            Some(c)
        } else {
            None
        }
    }

    pub fn as_image_data(&self) -> Option<&ImageData> {
        if let StoreItem::ImageData(s) = self {
            Some(s)
        } else {
            None
        }
    }

    pub fn as_encoded(&self) -> Option<&[u8]> {
        if let StoreItem::Encoded(data) = self {
            Some(data)
        } else if let StoreItem::String(s) = self {
            Some(s.as_bytes())
        } else {
            None
        }
    }
}

pub struct GlobalStore {
    pointer: Rid,
    storage: HashMap<i32, StoreItem>,
}

impl GlobalStore {
    pub fn new() -> Self {
        GlobalStore {
            pointer: 1,
            storage: HashMap::new(),
        }
    }

    pub fn store(&mut self, item: StoreItem) -> Rid {
        let rid = self.pointer;
        if self.storage.contains_key(&rid) {
            return -1;
        }
        self.storage.insert(rid, item);
        self.pointer = self.pointer.checked_add(1).unwrap_or(1);
        rid
    }

    pub fn store_encoded<T: Serialize>(&mut self, item: &T) -> Result<i32, postcard::Error> {
        let encoded = postcard::to_allocvec(item)?;
        Ok(self.store(StoreItem::Encoded(encoded)))
    }

    pub fn get(&self, rid: Rid) -> Option<&StoreItem> {
        self.storage.get(&rid)
    }

    pub fn get_mut(&mut self, rid: Rid) -> Option<&mut StoreItem> {
        self.storage.get_mut(&rid)
    }

    pub fn restore(&mut self, rid: Rid, item: StoreItem) {
        self.storage.insert(rid, item);
    }
    pub fn take(&mut self, rid: Rid) -> Option<StoreItem> {
        self.storage.remove(&rid)
    }

    pub fn remove(&mut self, rid: Rid) {
        self.storage.remove(&rid);
        if self.storage.is_empty() {
            self.pointer = 1;
        }
    }
}

impl Default for GlobalStore {
    fn default() -> Self {
        GlobalStore::new()
    }
}

impl ImageData {
    pub fn decode(bytes: Vec<u8>) -> anyhow::Result<Self> {
        let img = image::load_from_memory(&bytes)?.into_rgba8();
        Ok(Self {
            width: img.width().try_into()?,
            height: img.height().try_into()?,
            data: img.into_raw(),
            original: Some(bytes),
        })
    }

    pub fn from_response(bytes: Vec<u8>) -> Self {
        // Some processors need the response bytes before they can produce an image.
        if let Ok(img) = image::load_from_memory(&bytes)
            && let (Ok(width), Ok(height)) =
                (i32::try_from(img.width()), i32::try_from(img.height()))
        {
            return Self {
                width,
                height,
                data: img.into_rgba8().into_raw(),
                original: Some(bytes),
            };
        }
        Self {
            width: 0,
            height: 0,
            data: Vec::new(),
            original: Some(bytes),
        }
    }

    pub fn bytes(&self) -> anyhow::Result<(Vec<u8>, &'static str)> {
        if let Some(bytes) = &self.original {
            return crate::original_image(bytes.clone());
        }
        let rgba =
            image::RgbaImage::from_raw(self.width as u32, self.height as u32, self.data.clone())
                .ok_or_else(|| anyhow::anyhow!("Invalid pixel buffer"))?;
        let mut output = std::io::Cursor::new(Vec::new());
        // ponytail: opaque pages (every unscrambled page) go out as JPEG q90, ~5x smaller than PNG;
        // PNG only when there is transparency. Add a quality setting if anyone sees artifacts.
        if rgba.pixels().all(|pixel| pixel[3] == u8::MAX) {
            let rgb = image::DynamicImage::ImageRgba8(rgba).into_rgb8();
            image::codecs::jpeg::JpegEncoder::new_with_quality(&mut output, 90)
                .encode_image(&rgb)?;
            return Ok((output.into_inner(), "jpg"));
        }
        rgba.write_to(&mut output, image::ImageFormat::Png)?;
        Ok((output.into_inner(), "png"))
    }
}
