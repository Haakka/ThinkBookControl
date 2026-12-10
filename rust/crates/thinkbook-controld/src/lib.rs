#![forbid(unsafe_code)]

pub mod autoco;
pub mod backend;
pub mod daemon;
pub mod gpu;
pub mod helper;
pub mod legacy;
pub mod persistence;
pub mod smu;
pub mod socket;

#[cfg(test)]
mod tests;
