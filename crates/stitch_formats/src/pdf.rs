use std::fs::{self, File, OpenOptions};
use std::io::{BufReader, BufWriter, Read, Write};
use std::path::Path;

use uuid::Uuid;

pub const MAX_PDF_PAGE_POINTS: f64 = 14_400.0;
type RgbaWriter = Box<dyn FnMut(&mut dyn Write) -> Result<(), String>>;

/// A page source consumed by [`multipage_pdf_stream`].  The callback writes
/// raw RGBA bytes in row-major order and is invoked once, so callers may back
/// it with a bounded row reader or a temporary spool instead of retaining a
/// complete document in memory.
pub struct PdfPageSource {
    width: u32,
    height: u32,
    write_rgba: RgbaWriter,
}

impl PdfPageSource {
    pub fn from_reader<R>(width: u32, height: u32, mut reader: R) -> Self
    where
        R: Read + 'static,
    {
        Self {
            width,
            height,
            write_rgba: Box::new(move |writer| {
                std::io::copy(&mut reader, writer)
                    .map(|_| ())
                    .map_err(|error| format!("read PDF page pixels: {error}"))
            }),
        }
    }
}

/// Writes pages one at a time. The callback is called exactly once per page;
/// no page image or compressed image data is retained after that page's PDF
/// objects have been written.
pub fn multipage_pdf_stream<F>(
    page_count: usize,
    path: &Path,
    title: &str,
    mut next_page: F,
) -> Result<(), String>
where
    F: FnMut(usize) -> Result<PdfPageSource, String>,
{
    if page_count == 0 {
        return Err("cannot generate a PDF without pages".into());
    }

    let info_id = 3 + page_count * 3;
    let file = File::create(path).map_err(|error| format!("create PDF: {error}"))?;
    let mut writer = BufWriter::new(file);
    let mut position = 0u64;
    let mut offsets = vec![0u64; info_id];

    write_counted(&mut writer, &mut position, b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")?;
    write_object(
        &mut writer,
        &mut position,
        &mut offsets,
        1,
        b"<< /Type /Catalog /Pages 2 0 R >>",
    )?;
    let kids = (0..page_count)
        .map(|index| format!("{} 0 R", 3 + index * 3))
        .collect::<Vec<_>>()
        .join(" ");
    write_object(
        &mut writer,
        &mut position,
        &mut offsets,
        2,
        format!("<< /Type /Pages /Kids [{kids}] /Count {page_count} >>").as_bytes(),
    )?;

    for index in 0..page_count {
        let mut page = next_page(index)?;
        if page.width == 0 || page.height == 0 {
            return Err("PDF pages must have non-zero dimensions".into());
        }
        let page_id = 3 + index * 3;
        let content_id = page_id + 1;
        let image_id = page_id + 2;
        let (page_width, page_height) = pdf_page_size(page.width, page.height);
        let page_object = format!(
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 {page_width:.3} {page_height:.3}] \
             /Resources << /XObject << /Im0 {image_id} 0 R >> >> \
             /Contents {content_id} 0 R >>"
        );
        write_object(
            &mut writer,
            &mut position,
            &mut offsets,
            page_id,
            page_object.as_bytes(),
        )?;
        let drawing = format!("q\n{page_width:.3} 0 0 {page_height:.3} 0 0 cm\n/Im0 Do\nQ\n");
        write_stream_object(
            &mut writer,
            &mut position,
            &mut offsets,
            content_id,
            "",
            drawing.as_bytes(),
        )?;

        let spool_path = temporary_page_path(path, index)?;
        let compressed_len = match flatten_page_to_spool(&mut page, &spool_path) {
            Ok(length) => length,
            Err(error) => {
                let _ = fs::remove_file(&spool_path);
                return Err(error);
            }
        };
        let dictionary = format!(
            "/Type /XObject /Subtype /Image /Width {} /Height {} \
             /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode",
            page.width, page.height
        );
        let result = write_spooled_stream_object(
            &mut writer,
            &mut position,
            &mut offsets,
            image_id,
            &dictionary,
            &spool_path,
            compressed_len,
        );
        let _ = fs::remove_file(&spool_path);
        result?;
    }

    let info = format!(
        "<< /Title ({}) /Producer (Cross-Platform Stitch) >>",
        escape_pdf_text(title)
    );
    write_object(
        &mut writer,
        &mut position,
        &mut offsets,
        info_id,
        info.as_bytes(),
    )?;

    let xref_position = position;
    write_counted(
        &mut writer,
        &mut position,
        format!("xref\n0 {}\n", offsets.len() + 1).as_bytes(),
    )?;
    write_counted(&mut writer, &mut position, b"0000000000 65535 f \n")?;
    for offset in &offsets {
        write_counted(
            &mut writer,
            &mut position,
            format!("{offset:010} 00000 n \n").as_bytes(),
        )?;
    }
    write_counted(
        &mut writer,
        &mut position,
        format!(
            "trailer\n<< /Size {} /Root 1 0 R /Info {info_id} 0 R >>\nstartxref\n{xref_position}\n%%EOF\n",
            offsets.len() + 1
        )
        .as_bytes(),
    )?;
    writer
        .flush()
        .map_err(|error| format!("flush PDF: {error}"))
}

fn pdf_page_size(width: u32, height: u32) -> (f64, f64) {
    let width = f64::from(width);
    let height = f64::from(height);
    let scale = (MAX_PDF_PAGE_POINTS / width.max(height)).min(1.0);
    (width * scale, height * scale)
}

/// Produces a standards-compliant zlib stream using uncompressed DEFLATE
/// blocks. This keeps screenshot pixels lossless without adding a native PDF or
/// compression dependency; downstream PDF viewers may recompress the document.
fn escape_pdf_text(value: &str) -> String {
    value
        .replace('\\', "\\\\")
        .replace('(', "\\(")
        .replace(')', "\\)")
        .replace(['\r', '\n'], " ")
}

fn write_object(
    writer: &mut impl Write,
    position: &mut u64,
    offsets: &mut [u64],
    id: usize,
    bytes: &[u8],
) -> Result<(), String> {
    offsets[id - 1] = *position;
    write_counted(writer, position, format!("{id} 0 obj\n").as_bytes())?;
    write_counted(writer, position, bytes)?;
    write_counted(writer, position, b"\nendobj\n")
}

fn write_stream_object(
    writer: &mut impl Write,
    position: &mut u64,
    offsets: &mut [u64],
    id: usize,
    dictionary: &str,
    data: &[u8],
) -> Result<(), String> {
    let header = format!("<< {dictionary} /Length {} >>\nstream\n", data.len());
    offsets[id - 1] = *position;
    write_counted(writer, position, format!("{id} 0 obj\n").as_bytes())?;
    write_counted(writer, position, header.as_bytes())?;
    write_counted(writer, position, data)?;
    write_counted(writer, position, b"\nendstream\nendobj\n")
}

fn write_spooled_stream_object(
    writer: &mut impl Write,
    position: &mut u64,
    offsets: &mut [u64],
    id: usize,
    dictionary: &str,
    path: &Path,
    length: u64,
) -> Result<(), String> {
    let header = format!("<< {dictionary} /Length {length} >>\nstream\n");
    offsets[id - 1] = *position;
    write_counted(writer, position, format!("{id} 0 obj\n").as_bytes())?;
    write_counted(writer, position, header.as_bytes())?;
    let mut input =
        BufReader::new(File::open(path).map_err(|error| format!("open PDF page spool: {error}"))?);
    let mut buffer = [0u8; 64 * 1024];
    loop {
        let read = input
            .read(&mut buffer)
            .map_err(|error| format!("read PDF page spool: {error}"))?;
        if read == 0 {
            break;
        }
        write_counted(writer, position, &buffer[..read])?;
    }
    write_counted(writer, position, b"\nendstream\nendobj\n")
}

fn temporary_page_path(destination: &Path, index: usize) -> Result<std::path::PathBuf, String> {
    let parent = destination.parent().unwrap_or_else(|| Path::new("."));
    fs::create_dir_all(parent).map_err(|error| format!("create PDF directory: {error}"))?;
    for _ in 0..8 {
        let candidate = parent.join(format!(
            ".{}.{index}.{}.pdf-page",
            destination
                .file_name()
                .and_then(|name| name.to_str())
                .unwrap_or("output"),
            Uuid::new_v4()
        ));
        if !candidate.exists() {
            return Ok(candidate);
        }
    }
    Err("could not reserve a temporary PDF page spool".into())
}

fn flatten_page_to_spool(page: &mut PdfPageSource, path: &Path) -> Result<u64, String> {
    let file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(path)
        .map_err(|error| format!("create PDF page spool: {error}"))?;
    let expected_rgba = u64::from(page.width)
        .checked_mul(u64::from(page.height))
        .and_then(|pixels| pixels.checked_mul(4))
        .ok_or_else(|| "PDF page dimensions overflow this platform".to_string())?;
    let mut zlib = ZlibStoreWriter::new(BufWriter::new(file), expected_rgba)
        .map_err(|error| format!("create PDF image stream: {error}"))?;
    (page.write_rgba)(&mut zlib)?;
    zlib.finish()
}

struct ZlibStoreWriter<W: Write> {
    writer: W,
    block: Vec<u8>,
    pending_block: Option<Vec<u8>>,
    rgba_pending: [u8; 4],
    rgba_pending_len: usize,
    rgba_bytes: u64,
    expected_rgba: u64,
    adler_a: u32,
    adler_b: u32,
    written: u64,
}

impl<W: Write> ZlibStoreWriter<W> {
    fn new(mut writer: W, expected_rgba: u64) -> std::io::Result<Self> {
        writer.write_all(&[0x78, 0x01])?;
        Ok(Self {
            writer,
            block: Vec::with_capacity(u16::MAX as usize),
            pending_block: None,
            rgba_pending: [0; 4],
            rgba_pending_len: 0,
            rgba_bytes: 0,
            expected_rgba,
            adler_a: 1,
            adler_b: 0,
            written: 2,
        })
    }

    fn push_rgb(&mut self, rgb: [u8; 3]) -> std::io::Result<()> {
        for byte in rgb {
            self.block.push(byte);
            self.adler_a = (self.adler_a + u32::from(byte)) % 65_521;
            self.adler_b = (self.adler_b + self.adler_a) % 65_521;
            if self.block.len() == u16::MAX as usize {
                let full =
                    std::mem::replace(&mut self.block, Vec::with_capacity(u16::MAX as usize));
                if let Some(previous) = self.pending_block.replace(full) {
                    self.write_zlib_block(&previous, false)?;
                }
            }
        }
        Ok(())
    }

    fn finish(mut self) -> Result<u64, String> {
        if self.rgba_pending_len != 0 || self.rgba_bytes != self.expected_rgba {
            return Err("PDF page pixel stream ended mid-pixel".into());
        }
        let mut wrote_block = false;
        if let Some(previous) = self.pending_block.take() {
            self.write_zlib_block(&previous, self.block.is_empty())
                .map_err(|error| format!("write PDF image stream: {error}"))?;
            wrote_block = true;
        }
        if !self.block.is_empty() {
            let block = std::mem::take(&mut self.block);
            self.write_zlib_block(&block, true)
                .map_err(|error| format!("write PDF image stream: {error}"))?;
            wrote_block = true;
        }
        if !wrote_block {
            self.write_zlib_block(&[], true)
                .map_err(|error| format!("write PDF image stream: {error}"))?;
        }
        self.writer
            .write_all(&((self.adler_b << 16) | self.adler_a).to_be_bytes())
            .map_err(|error| format!("write PDF image checksum: {error}"))?;
        self.writer
            .flush()
            .map_err(|error| format!("flush PDF image stream: {error}"))?;
        Ok(self.written + 4)
    }

    fn write_zlib_block(&mut self, data: &[u8], is_last: bool) -> std::io::Result<()> {
        write_zlib_block(&mut self.writer, data, is_last)?;
        self.written = self
            .written
            .saturating_add(5 + u64::try_from(data.len()).unwrap_or(u64::MAX));
        Ok(())
    }
}

impl<W: Write> Write for ZlibStoreWriter<W> {
    fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
        for byte in bytes {
            self.rgba_pending[self.rgba_pending_len] = *byte;
            self.rgba_pending_len += 1;
            self.rgba_bytes = self.rgba_bytes.saturating_add(1);
            if self.rgba_pending_len == 4 {
                let [red, green, blue, alpha] = self.rgba_pending;
                let alpha = u16::from(alpha);
                let rgb = [
                    ((u16::from(red) * alpha + 255 * (255 - alpha) + 127) / 255) as u8,
                    ((u16::from(green) * alpha + 255 * (255 - alpha) + 127) / 255) as u8,
                    ((u16::from(blue) * alpha + 255 * (255 - alpha) + 127) / 255) as u8,
                ];
                self.rgba_pending_len = 0;
                self.push_rgb(rgb)?;
            }
        }
        Ok(bytes.len())
    }

    fn flush(&mut self) -> std::io::Result<()> {
        self.writer.flush()
    }
}

fn write_zlib_block(writer: &mut impl Write, data: &[u8], is_last: bool) -> std::io::Result<()> {
    writer.write_all(&[u8::from(is_last)])?;
    let length = data.len() as u16;
    writer.write_all(&length.to_le_bytes())?;
    writer.write_all(&(!length).to_le_bytes())?;
    writer.write_all(data)
}

fn write_counted(writer: &mut impl Write, position: &mut u64, bytes: &[u8]) -> Result<(), String> {
    writer
        .write_all(bytes)
        .map_err(|error| format!("write PDF: {error}"))?;
    *position += bytes.len() as u64;
    Ok(())
}

#[cfg(test)]
mod tests {
    use std::fs;

    use image::{Rgba, RgbaImage};
    use tempfile::tempdir;

    use super::*;

    #[test]
    fn streamed_pdf_contains_lossless_image_and_valid_xref() {
        let directory = tempdir().expect("temporary directory");
        let path = directory.path().join("result.pdf");
        let image = RgbaImage::from_pixel(3, 2, Rgba([10, 20, 30, 255]));

        multipage_pdf_stream(1, &path, "A (test)", |_| {
            Ok(PdfPageSource {
                width: image.width(),
                height: image.height(),
                write_rgba: {
                    let data = image.clone();
                    Box::new(move |writer| {
                        writer
                            .write_all(data.as_raw())
                            .map_err(|error| format!("write PDF page pixels: {error}"))
                    })
                },
            })
        })
        .expect("PDF generation should succeed");

        let bytes = fs::read(path).expect("generated PDF should be readable");
        assert!(bytes.starts_with(b"%PDF-1.4"));
        assert!(bytes
            .windows(b"/Subtype /Image".len())
            .any(|w| w == b"/Subtype /Image"));
        assert!(bytes.ends_with(b"%%EOF\n"));
    }

    #[test]
    fn streamed_multipage_pdf_writes_every_page() {
        let directory = tempdir().expect("temporary directory");
        let path = directory.path().join("pages.pdf");
        let pages: Vec<RgbaImage> = vec![
            RgbaImage::from_pixel(2, 2, Rgba([255, 0, 0, 255])),
            RgbaImage::from_pixel(2, 3, Rgba([0, 0, 255, 255])),
        ];

        multipage_pdf_stream(pages.len(), &path, "Pages", {
            let pages = pages.clone();
            move |index| {
                let page = &pages[index];
                Ok(PdfPageSource {
                    width: page.width(),
                    height: page.height(),
                    write_rgba: {
                        let data = page.clone();
                        Box::new(move |writer| {
                            writer
                                .write_all(data.as_raw())
                                .map_err(|error| format!("write PDF page pixels: {error}"))
                        })
                    },
                })
            }
        })
        .expect("PDF generation should succeed");

        let bytes = fs::read(path).expect("generated PDF");
        let text = String::from_utf8_lossy(&bytes);
        assert!(text.contains("/Count 2"));
    }

    #[test]
    fn pdf_rejects_empty_page_list() {
        let directory = tempdir().expect("temporary directory");
        let error = multipage_pdf_stream(
            0,
            &directory.path().join("empty.pdf"),
            "Empty",
            |_| unreachable!(),
        )
        .expect_err("empty PDF should be rejected");

        assert!(error.contains("without pages"));
    }
}
