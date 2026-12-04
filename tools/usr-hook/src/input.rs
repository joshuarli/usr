use std::io::Read;

/// Hook stdin, remembering every byte consumed so a fallback can replay them.
pub struct Input {
    consumed: Vec<u8>,
    eof: bool,
}

impl Input {
    pub fn stdin() -> Self {
        Input { consumed: Vec::new(), eof: false }
    }

    /// Read up to `limit` bytes from the start of stdin, like Python's `read(limit)`.
    pub fn read_up_to(&mut self, limit: usize) -> std::io::Result<&[u8]> {
        let mut stdin = std::io::stdin().lock();
        while self.consumed.len() < limit && !self.eof {
            let start = self.consumed.len();
            let want = (limit - start).min(1 << 16);
            self.consumed.resize(start + want, 0);
            match stdin.read(&mut self.consumed[start..]) {
                Ok(0) => {
                    self.consumed.truncate(start);
                    self.eof = true;
                }
                Ok(n) => self.consumed.truncate(start + n),
                Err(error) if error.kind() == std::io::ErrorKind::Interrupted => self.consumed.truncate(start),
                Err(error) => {
                    self.consumed.truncate(start);
                    return Err(error);
                }
            }
        }
        Ok(&self.consumed[..self.consumed.len().min(limit)])
    }

    /// Read stdin to EOF, like Python's `read()` or `json.load(sys.stdin)`.
    pub fn read_all(&mut self) -> std::io::Result<&[u8]> {
        self.read_up_to(usize::MAX)
    }

    /// Every byte the reference would read: what was consumed plus the rest of stdin.
    pub fn drain(&mut self) -> std::io::Result<&[u8]> {
        self.read_all()
    }
}
