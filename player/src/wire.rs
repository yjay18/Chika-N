// Adapted from aidoku-rs (MIT), Copyright (c) 2022-2025 Skittyblock.

use aidoku::{HashMap, PageContext};
use serde::{Deserialize, Serialize};

// The upstream imports feature adds wasm-only functions and changes PageContent's
// variant order. Mirror the guest layout without linking those functions natively.
#[derive(Debug, Deserialize)]
pub enum PageContent {
    Url(String, Option<PageContext>),
    Text(String),
    Image(i32),
    Zip(String, String),
}

#[derive(Debug, Deserialize)]
pub struct Page {
    pub content: PageContent,
    pub thumbnail: Option<String>,
    pub has_description: bool,
    pub description: Option<String>,
}

#[derive(Serialize)]
pub(crate) struct ImageRequest {
    pub url: Option<String>,
    pub headers: HashMap<String, String>,
}

#[derive(Serialize)]
pub(crate) struct ImageResponse {
    pub code: u16,
    pub headers: HashMap<String, String>,
    pub request: ImageRequest,
    pub image: i32,
}

#[derive(Debug, Deserialize, Serialize)]
pub struct MangaPageResult {
    pub entries: Vec<aidoku::Manga>,
    pub has_next_page: bool,
}
