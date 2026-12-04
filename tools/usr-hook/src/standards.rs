//! Native port of the standards hook; see the reference in fallback.rs.

use crate::Outcome;
use crate::input::Input;

pub fn hook(_input: &mut Input) -> Outcome {
    Outcome::Fallback
}
