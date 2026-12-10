use std::io::{self, BufRead, BufReader, Read};

use serde::{Deserialize, Deserializer, Serialize, Serializer};
use serde_json::Value;

pub const SOCKET_PATH: &str = "/var/run/thinkbook-control.sock";
pub const MAX_FRAME_BYTES: usize = 524_288;

#[derive(Debug, Clone, Copy, Serialize, Deserialize)]
#[serde(untagged)]
pub enum UnixMillis {
    Integer(i64),
    Fractional(
        #[serde(
            deserialize_with = "finite_float",
            serialize_with = "serialize_finite_float"
        )]
        f64,
    ),
}

fn finite_float<'de, D: Deserializer<'de>>(deserializer: D) -> Result<f64, D::Error> {
    let value = f64::deserialize(deserializer)?;
    if value.is_finite() {
        Ok(value)
    } else {
        Err(serde::de::Error::custom("Unix milliseconds must be finite"))
    }
}

fn serialize_finite_float<S: Serializer>(value: &f64, serializer: S) -> Result<S::Ok, S::Error> {
    if value.is_finite() {
        serializer.serialize_f64(*value)
    } else {
        Err(serde::ser::Error::custom(
            "Unix milliseconds must be finite",
        ))
    }
}

impl PartialEq for UnixMillis {
    fn eq(&self, other: &Self) -> bool {
        match (*self, *other) {
            (Self::Integer(a), Self::Integer(b)) => a == b,
            (Self::Fractional(a), Self::Fractional(b)) => a == b,
            (Self::Integer(integer), Self::Fractional(float))
            | (Self::Fractional(float), Self::Integer(integer)) => {
                exact_i64(float) == Some(integer)
            }
        }
    }
}

pub(crate) fn exact_i64(float: f64) -> Option<i64> {
    // The upper bound is exclusive because i64::MAX rounds to 2^63.
    (float.fract() == 0.0 && (i64::MIN as f64..-(i64::MIN as f64)).contains(&float))
        .then_some(float as i64)
}

impl Default for UnixMillis {
    fn default() -> Self {
        Self::Integer(0)
    }
}

impl UnixMillis {
    pub fn as_f64(self) -> f64 {
        match self {
            Self::Integer(ms) => ms as f64,
            Self::Fractional(ms) => ms,
        }
    }
}

#[derive(Debug, thiserror::Error)]
pub enum WireError {
    #[error("IPC frame exceeds the size limit")]
    FrameTooLarge,
    #[error("EOF before IPC frame terminator")]
    IncompleteFrame,
    #[error(transparent)]
    Io(#[from] io::Error),
    #[error(transparent)]
    Json(#[from] serde_json::Error),
}

fn sorted_value(value: &impl Serialize) -> Result<Value, serde_json::Error> {
    let mut value = serde_json::to_value(value)?;
    value.sort_all_objects();
    Ok(value)
}

pub fn encode_json(value: &impl Serialize) -> Result<Vec<u8>, serde_json::Error> {
    let mut output = Vec::new();
    sorted_value(value)?.serialize(&mut serde_json::Serializer::with_formatter(
        &mut output,
        SwiftCompact,
    ))?;
    Ok(output)
}

/// A Swift-style Double description, also used by the CLI's display output.
pub fn describe_double(value: f64) -> String {
    let text = format!("{value:?}");
    if let Some((mantissa, exponent)) = text.split_once('e')
        && let Ok(exponent) = exponent.parse::<i32>()
    {
        return format!("{mantissa}e{exponent:+03}");
    }
    text
}

fn write_double(writer: &mut (impl io::Write + ?Sized), value: f64) -> io::Result<()> {
    let text = describe_double(value);
    writer.write_all(text.strip_suffix(".0").unwrap_or(&text).as_bytes())
}

struct SwiftCompact;

impl serde_json::ser::Formatter for SwiftCompact {
    fn write_f64<W: ?Sized + io::Write>(&mut self, writer: &mut W, value: f64) -> io::Result<()> {
        write_double(writer, value)
    }
}

pub fn pretty_json(value: &impl Serialize) -> Result<Vec<u8>, serde_json::Error> {
    let mut output = Vec::new();
    sorted_value(value)?.serialize(&mut serde_json::Serializer::with_formatter(
        &mut output,
        SwiftPretty::default(),
    ))?;
    Ok(output)
}

#[derive(Default)]
struct SwiftPretty {
    depth: usize,
}

impl SwiftPretty {
    fn newline(&self, writer: &mut impl io::Write) -> io::Result<()> {
        writer.write_all(b"\n")?;
        for _ in 0..self.depth {
            writer.write_all(b"  ")?;
        }
        Ok(())
    }
}

impl serde_json::ser::Formatter for SwiftPretty {
    fn write_f64<W: ?Sized + io::Write>(&mut self, writer: &mut W, value: f64) -> io::Result<()> {
        write_double(writer, value)
    }

    fn begin_array<W: ?Sized + io::Write>(&mut self, writer: &mut W) -> io::Result<()> {
        self.depth += 1;
        writer.write_all(b"[\n")
    }

    fn end_array<W: ?Sized + io::Write>(&mut self, mut writer: &mut W) -> io::Result<()> {
        self.depth -= 1;
        self.newline(&mut writer)?;
        writer.write_all(b"]")
    }

    fn begin_array_value<W: ?Sized + io::Write>(
        &mut self,
        writer: &mut W,
        first: bool,
    ) -> io::Result<()> {
        if !first {
            writer.write_all(b",\n")?;
        }
        for _ in 0..self.depth {
            writer.write_all(b"  ")?;
        }
        Ok(())
    }

    fn begin_object<W: ?Sized + io::Write>(&mut self, writer: &mut W) -> io::Result<()> {
        self.depth += 1;
        writer.write_all(b"{\n")
    }

    fn end_object<W: ?Sized + io::Write>(&mut self, mut writer: &mut W) -> io::Result<()> {
        self.depth -= 1;
        self.newline(&mut writer)?;
        writer.write_all(b"}")
    }

    fn begin_object_key<W: ?Sized + io::Write>(
        &mut self,
        writer: &mut W,
        first: bool,
    ) -> io::Result<()> {
        self.begin_array_value(writer, first)
    }

    fn begin_object_value<W: ?Sized + io::Write>(&mut self, writer: &mut W) -> io::Result<()> {
        writer.write_all(b" : ")
    }
}

pub fn encode_frame(value: &impl Serialize) -> Result<Vec<u8>, WireError> {
    let mut frame = encode_json(value)?;
    if frame.len() >= MAX_FRAME_BYTES {
        return Err(WireError::FrameTooLarge);
    }
    frame.push(b'\n');
    Ok(frame)
}

pub struct FrameReader<R> {
    reader: BufReader<R>,
}

impl<R: Read> FrameReader<R> {
    pub fn new(reader: R) -> Self {
        Self {
            reader: BufReader::new(reader),
        }
    }

    /// Read one LF-terminated frame, returning the payload without the LF.
    /// After any framing error the connection should be discarded.
    pub fn read_frame(&mut self) -> Result<Option<Vec<u8>>, WireError> {
        let mut frame = Vec::new();
        loop {
            let available = match self.reader.fill_buf() {
                Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
                result => result?,
            };
            if available.is_empty() {
                return if frame.is_empty() {
                    Ok(None)
                } else {
                    Err(WireError::IncompleteFrame)
                };
            }
            let lf = available.iter().position(|&byte| byte == b'\n');
            let consumed = lf.map_or(available.len(), |end| end + 1);
            if frame.len() + consumed > MAX_FRAME_BYTES
                || (lf.is_none() && frame.len() + consumed == MAX_FRAME_BYTES)
            {
                return Err(WireError::FrameTooLarge);
            }
            frame.extend_from_slice(&available[..lf.unwrap_or(consumed)]);
            self.reader.consume(consumed);
            if lf.is_some() {
                return Ok(Some(frame));
            }
        }
    }
}
