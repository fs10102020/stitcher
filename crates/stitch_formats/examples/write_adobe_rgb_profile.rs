//! Writes the Adobe RGB (1998) reference ICC profile used by the color
//! reference tests.
//!
//! The profile is built by tintbox (the same code that parses embedded
//! profiles in the product) and written once to
//! `fixtures/color-reference/adobe-rgb.icc`, where the lcms2 `transicc`
//! reference tool consumes the exact same bytes the decode path sees.
//!
//! Usage: cargo run -p stitch_formats --example write_adobe_rgb_profile -- <output.icc>

use std::path::PathBuf;

use tintbox::color::{CIExyY, CIExyYTriple};
use tintbox::curve::build_gamma;
use tintbox::profile::virtuals::build_rgb_profile;

fn main() {
    let output = std::env::args()
        .nth(1)
        .map(PathBuf::from)
        .expect("usage: write_adobe_rgb_profile <output.icc>");

    // Adobe RGB (1998): D65 white point, Adobe primaries, gamma 2.2.
    let white_point = CIExyY {
        x: 0.3127,
        y: 0.3290,
        yy: 1.0,
    };
    let primaries = CIExyYTriple {
        red: CIExyY {
            x: 0.6400,
            y: 0.3300,
            yy: 1.0,
        },
        green: CIExyY {
            x: 0.2100,
            y: 0.7100,
            yy: 1.0,
        },
        blue: CIExyY {
            x: 0.1500,
            y: 0.0600,
            yy: 1.0,
        },
    };
    let transfer = build_gamma(2.2);
    let profile = build_rgb_profile(white_point, primaries, &transfer, "Adobe RGB (1998)");
    let bytes = tintbox::profile::serialize::save_to_mem(&profile)
        .expect("Adobe RGB profile must serialize");
    std::fs::write(&output, bytes).expect("write profile");
    eprintln!(
        "wrote {} bytes to {}",
        std::fs::metadata(&output).unwrap().len(),
        output.display()
    );
}
