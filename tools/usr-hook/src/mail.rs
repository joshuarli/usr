//! Native port of `agent-mail hook EVENT`; see the reference in fallback.rs.

use crate::Outcome;
use crate::input::Input;

pub fn hook(_input: &mut Input, _event: &str) -> Outcome {
    Outcome::Fallback
}
