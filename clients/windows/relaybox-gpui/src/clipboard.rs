use anyhow::{anyhow, Result};
use arboard::{Clipboard, ImageData};
use image::{ImageBuffer, Luma, RgbaImage};
use qrcode::QrCode;
use std::borrow::Cow;
use std::io::Cursor;

pub enum ClipboardContent {
    ImagePng(Vec<u8>),
    Text(String),
    Empty,
}

pub fn read_clipboard() -> ClipboardContent {
    let Ok(mut cb) = Clipboard::new() else {
        return ClipboardContent::Empty;
    };
    if let Ok(img) = cb.get_image() {
        if let Some(rgba) =
            RgbaImage::from_raw(img.width as u32, img.height as u32, img.bytes.into_owned())
        {
            let mut png = Vec::new();
            if rgba
                .write_to(&mut Cursor::new(&mut png), image::ImageFormat::Png)
                .is_ok()
            {
                return ClipboardContent::ImagePng(png);
            }
        }
    }
    if let Ok(txt) = cb.get_text() {
        if !txt.trim().is_empty() {
            return ClipboardContent::Text(txt);
        }
    }
    ClipboardContent::Empty
}

pub fn write_text(text: &str) -> Result<()> {
    let mut cb = Clipboard::new().map_err(|e| anyhow!("{e}"))?;
    cb.set_text(text.to_string()).map_err(|e| anyhow!("{e}"))?;
    Ok(())
}

pub fn write_image_bytes(bytes: &[u8]) -> Result<()> {
    let dyn_img = image::load_from_memory(bytes)?;
    let rgba = dyn_img.to_rgba8();
    let (w, h) = rgba.dimensions();
    let mut cb = Clipboard::new().map_err(|e| anyhow!("{e}"))?;
    cb.set_image(ImageData {
        width: w as usize,
        height: h as usize,
        bytes: Cow::Owned(rgba.into_raw()),
    })
    .map_err(|e| anyhow!("{e}"))?;
    Ok(())
}

/// Offline QR code PNG generator so Windows GPUI can share server configs even when offline.
pub fn generate_qr_png(content: &str) -> Result<Vec<u8>> {
    let code = QrCode::new(content.as_bytes())?;
    let img: ImageBuffer<Luma<u8>, Vec<u8>> = code
        .render::<Luma<u8>>()
        .min_dimensions(240, 240)
        .quiet_zone(true)
        .build();
    let mut out = Vec::new();
    img.write_to(&mut Cursor::new(&mut out), image::ImageFormat::Png)?;
    Ok(out)
}
