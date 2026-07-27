use image::GrayImage;

pub fn build_pyramid(img: &GrayImage, num_levels: u32) -> Vec<GrayImage> {
    let num_levels = num_levels.max(1);
    let mut levels = Vec::with_capacity(num_levels as usize);
    levels.push(img.clone());

    for _ in 1..num_levels {
        let Some(prev) = levels.last() else {
            break;
        };
        let w = prev.width() / 2;
        let h = prev.height() / 2;
        if w < 16 || h < 16 {
            break;
        }
        let down = downsample_halve(prev);
        levels.push(down);
    }

    levels
}

fn downsample_halve(img: &GrayImage) -> GrayImage {
    let w = img.width() / 2;
    let h = img.height() / 2;
    let mut out = GrayImage::new(w, h);

    for y in 0..h {
        for x in 0..w {
            let x2 = (x * 2).min(img.width() - 1);
            let y2 = (y * 2).min(img.height() - 1);
            let x3 = (x * 2 + 1).min(img.width() - 1);
            let y3 = (y * 2 + 1).min(img.height() - 1);

            let v00 = img.get_pixel(x2, y2).0[0] as u32;
            let v10 = img.get_pixel(x3, y2).0[0] as u32;
            let v01 = img.get_pixel(x2, y3).0[0] as u32;
            let v11 = img.get_pixel(x3, y3).0[0] as u32;

            let avg = ((v00 + v10 + v01 + v11 + 2) / 4) as u8;
            out.put_pixel(x, y, image::Luma([avg]));
        }
    }

    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_pyramid_halving() {
        let img = GrayImage::from_raw(64, 64, vec![128u8; 4096]).unwrap();
        let py = build_pyramid(&img, 3);
        assert_eq!(py.len(), 3);
        assert_eq!(py[1].width(), 32);
        assert_eq!(py[2].width(), 16);
    }
}
