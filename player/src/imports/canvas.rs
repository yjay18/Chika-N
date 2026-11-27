// Adapted from aidoku-rs (MIT), Copyright (c) 2022-2025 Skittyblock.

use crate::{
    FFIResult, HostState, Ptr, Rid,
    libs::{ImageData, StoreItem},
};
use aidoku::canvas::PathOp;
use euclid::Angle;
use raqote::{DrawOptions, DrawTarget, LineCap, LineJoin, Source, Transform};
use wasmi::Caller;

enum Result {
    Success,
    InvalidContext,
    InvalidImagePointer,
    InvalidImage,
    // InvalidSrcRec,
    // InvalidResult,
    // InvalidBounds,
    InvalidPath,
    InvalidStyle,
    InvalidData,
}

impl From<Result> for i32 {
    fn from(result: Result) -> i32 {
        match result {
            Result::Success => 0,
            Result::InvalidContext => -1,
            Result::InvalidImagePointer => -2,
            Result::InvalidImage => -3,
            // Result::InvalidSrcRec => -4,
            // Result::InvalidResult => -5,
            // Result::InvalidBounds => -6,
            Result::InvalidPath => -7,
            Result::InvalidStyle => -8,
            Result::InvalidData => -11,
        }
    }
}

fn path_to_raqote_path(path: aidoku::canvas::Path) -> raqote::Path {
    let mut result = raqote::PathBuilder::new();
    for op in path.ops.iter() {
        match op {
            PathOp::MoveTo(point) => result.move_to(point.x, point.y),
            PathOp::LineTo(point) => result.line_to(point.x, point.y),
            PathOp::QuadTo(to, control) => result.quad_to(control.x, control.y, to.x, to.y),
            PathOp::CubicTo(to, c1, c2) => result.cubic_to(c1.x, c1.y, c2.x, c2.y, to.x, to.y),
            PathOp::Arc(to, radius, start, sweep) => {
                result.arc(to.x, to.y, *radius, *start, *sweep)
            }
            PathOp::Close => result.close(),
        }
    }
    result.finish()
}

pub fn new_context(mut env: Caller<'_, HostState>, width: f32, height: f32) -> Rid {
    if width < 1.0
        || height < 1.0
        || !width.is_finite()
        || !height.is_finite()
        || width * height > 32_000_000.0
    {
        return -6;
    }
    let canvas = DrawTarget::new(width as i32, height as i32);
    env.data_mut()
        .store
        .store(StoreItem::Canvas(Box::new(canvas)))
}
pub fn set_transform(
    mut env: Caller<'_, HostState>,
    context: Rid,
    translate_x: f32,
    translate_y: f32,
    scale_x: f32,
    scale_y: f32,
    rotate_angle: f32,
) -> FFIResult {
    let Some(canvas) = env
        .data_mut()
        .store
        .get_mut(context)
        .and_then(|item| item.as_canvas())
    else {
        return Result::InvalidContext.into();
    };
    canvas.set_transform(
        &Transform::translation(translate_x, translate_y)
            .then_scale(scale_x, scale_y)
            .then_rotate(Angle {
                radians: rotate_angle,
            }),
    );
    Result::Success.into()
}
#[allow(clippy::too_many_arguments)]
pub fn copy_image(
    env: Caller<'_, HostState>,
    context: Rid,
    image: Rid,
    src_x: f32,
    src_y: f32,
    src_width: f32,
    src_height: f32,
    dst_x: f32,
    dst_y: f32,
    dst_width: f32,
    dst_height: f32,
) -> FFIResult {
    paint_image(
        env,
        context,
        image,
        Some([src_x, src_y, src_width, src_height]),
        [dst_x, dst_y, dst_width, dst_height],
    )
}

pub fn draw_image(
    env: Caller<'_, HostState>,
    context: Rid,
    image: Rid,
    dst_x: f32,
    dst_y: f32,
    dst_width: f32,
    dst_height: f32,
) -> FFIResult {
    paint_image(
        env,
        context,
        image,
        None,
        [dst_x, dst_y, dst_width, dst_height],
    )
}

fn paint_image(
    mut env: Caller<'_, HostState>,
    context: Rid,
    rid: Rid,
    source: Option<[f32; 4]>,
    [dx, dy, dw, dh]: [f32; 4],
) -> FFIResult {
    let Some(image) = env.data().store.get(rid).and_then(StoreItem::as_image_data) else {
        return -2;
    };
    let [x, y, w, h] = source.unwrap_or([0.0, 0.0, image.width as f32, image.height as f32]);
    if [x, y, w, h, dx, dy, dw, dh].iter().any(|v| !v.is_finite())
        || x < 0.0
        || y < 0.0
        || w < 1.0
        || h < 1.0
        || dw <= 0.0
        || dh <= 0.0
        || x + w > image.width as f32
        || y + h > image.height as f32
    {
        return -6;
    }
    let (x, y, w, h) = (x as usize, y as usize, w as usize, h as usize);
    let stride = image.width as usize * 4;
    let mut pixels = Vec::with_capacity(w * h);
    for row in y..y + h {
        for pixel in image.data[row * stride + x * 4..row * stride + (x + w) * 4].chunks_exact(4) {
            let alpha = pixel[3];
            let premultiply = |v: u8| ((u16::from(v) * u16::from(alpha) + 127) / 255) as u8;
            pixels.push(u32::from_be_bytes([
                alpha,
                premultiply(pixel[0]),
                premultiply(pixel[1]),
                premultiply(pixel[2]),
            ]));
        }
    }
    let Some(canvas) = env
        .data_mut()
        .store
        .get_mut(context)
        .and_then(StoreItem::as_canvas)
    else {
        return -1;
    };
    canvas.draw_image_with_size_at(
        dw,
        dh,
        dx,
        dy,
        &raqote::Image {
            width: w as i32,
            height: h as i32,
            data: &pixels,
        },
        &DrawOptions::default(),
    );
    0
}
pub fn fill(
    mut env: Caller<'_, HostState>,
    context: Rid,
    path_ptr: Ptr,
    r: f32,
    g: f32,
    b: f32,
    a: f32,
) -> FFIResult {
    let Some(path): Option<aidoku::canvas::Path> = env
        .data()
        .read_item_bytes(&env, path_ptr)
        .ok()
        .and_then(|data| postcard::from_bytes(&data).ok())
    else {
        return Result::InvalidPath.into();
    };
    let Some(canvas) = env
        .data_mut()
        .store
        .get_mut(context)
        .and_then(|item| item.as_canvas())
    else {
        return Result::InvalidContext.into();
    };
    let final_path = path_to_raqote_path(path);
    canvas.fill(
        &final_path,
        &Source::Solid(raqote::SolidSource {
            r: r as u8,
            g: g as u8,
            b: b as u8,
            a: (a * 255.0) as u8,
        }),
        &DrawOptions::default(),
    );
    Result::Success.into()
}
pub fn stroke(
    mut env: Caller<'_, HostState>,
    context: Rid,
    path_ptr: Ptr,
    style_ptr: Ptr,
) -> FFIResult {
    let Some(path): Option<aidoku::canvas::Path> = env
        .data()
        .read_item_bytes(&env, path_ptr)
        .ok()
        .and_then(|data| postcard::from_bytes(&data).ok())
    else {
        return Result::InvalidPath.into();
    };
    let Some(style): Option<aidoku::canvas::StrokeStyle> = env
        .data()
        .read_item_bytes(&env, style_ptr)
        .ok()
        .and_then(|data| postcard::from_bytes(&data).ok())
    else {
        return Result::InvalidStyle.into();
    };
    let Some(canvas) = env
        .data_mut()
        .store
        .get_mut(context)
        .and_then(|item| item.as_canvas())
    else {
        return Result::InvalidContext.into();
    };
    let final_path = path_to_raqote_path(path);
    canvas.stroke(
        &final_path,
        &Source::Solid(raqote::SolidSource {
            r: style.color.red as u8,
            g: style.color.green as u8,
            b: style.color.blue as u8,
            a: (style.color.alpha * 255.0) as u8,
        }),
        &raqote::StrokeStyle {
            width: style.width,
            cap: match style.cap {
                aidoku::canvas::LineCap::Butt => LineCap::Butt,
                aidoku::canvas::LineCap::Round => LineCap::Round,
                aidoku::canvas::LineCap::Square => LineCap::Square,
            },
            join: match style.join {
                aidoku::canvas::LineJoin::Miter => LineJoin::Miter,
                aidoku::canvas::LineJoin::Round => LineJoin::Round,
                aidoku::canvas::LineJoin::Bevel => LineJoin::Bevel,
            },
            miter_limit: style.miter_limit,
            dash_array: style.dash_array,
            dash_offset: style.dash_offset,
        },
        &DrawOptions::default(),
    );
    Result::Success.into()
}
#[allow(clippy::too_many_arguments)]
pub fn draw_text(
    mut _env: Caller<'_, HostState>,
    _context: Rid,
    _text_ptr: Ptr,
    _text_len: u32,
    _size: f32,
    _x: f32,
    _y: f32,
    _font: Rid,
    _r: f32,
    _g: f32,
    _b: f32,
    _a: f32,
) -> FFIResult {
    -10
}
pub fn get_image(mut env: Caller<'_, HostState>, context: Rid) -> Rid {
    let Some(canvas) = env
        .data_mut()
        .store
        .get_mut(context)
        .and_then(|item| item.as_canvas())
    else {
        return Result::InvalidContext.into();
    };
    let data = canvas
        .get_data()
        .iter()
        .flat_map(|pixel| {
            let [a, r, g, b] = pixel.to_be_bytes();
            let straight = |v: u8| {
                (u32::from(v) * 255)
                    .checked_div(u32::from(a))
                    .unwrap_or(0)
                    .min(255) as u8
            };
            [straight(r), straight(g), straight(b), a]
        })
        .collect();
    let image = ImageData {
        data,
        width: canvas.width(),
        height: canvas.height(),
        original: None,
    };
    env.data_mut().store.store(StoreItem::ImageData(image))
}

pub fn new_font(mut _env: Caller<'_, HostState>, _name_ptr: Ptr, _name_len: u32) -> FFIResult {
    -10
}
pub fn system_font(mut _env: Caller<'_, HostState>, _weight: i32) -> Rid {
    -10
}
pub fn load_font(_env: Caller<'_, HostState>, _url_ptr: Ptr, _url_len: u32) -> FFIResult {
    -10
}

pub fn new_image(mut env: Caller<'_, HostState>, data_ptr: Ptr, data_len: u32) -> FFIResult {
    let Ok(data) = env.data().read_bytes(&env, data_ptr, data_len) else {
        return Result::InvalidData.into();
    };
    let Ok(image) = ImageData::decode(data) else {
        return Result::InvalidData.into();
    };
    env.data_mut().store.store(StoreItem::ImageData(image))
}
pub fn get_image_data(mut env: Caller<'_, HostState>, image_rid: Rid) -> FFIResult {
    let Some(image) = env
        .data()
        .store
        .get(image_rid)
        .and_then(|item| item.as_image_data())
    else {
        return Result::InvalidImagePointer.into();
    };
    let bytes = if let Some(original) = &image.original {
        original.clone()
    } else {
        let Ok((bytes, _)) = image.bytes() else {
            return Result::InvalidImage.into();
        };
        bytes
    };
    env.data_mut().store.store(StoreItem::Encoded(bytes))
}
pub fn get_image_width(env: Caller<'_, HostState>, image_rid: Rid) -> f32 {
    let Some(image) = env
        .data()
        .store
        .get(image_rid)
        .and_then(|item| item.as_image_data())
    else {
        return Into::<i32>::into(Result::InvalidImagePointer) as f32;
    };
    image.width as f32
}
pub fn get_image_height(env: Caller<'_, HostState>, image_rid: Rid) -> f32 {
    let Some(image) = env
        .data()
        .store
        .get(image_rid)
        .and_then(|item| item.as_image_data())
    else {
        return Into::<i32>::into(Result::InvalidImagePointer) as f32;
    };
    image.height as f32
}
