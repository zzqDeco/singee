//! Thin lock-free SPSC ring-buffer wrappers backed by `rtrb`.
//!
//! All heap allocation happens strictly in [`sample_ring_buffer`]; `push_slice`
//! and `pop_slice` perform zero allocations and zero blocking operations.

/// Producer endpoint of a single-producer, single-consumer `f32` ring buffer.
pub struct SampleProducer {
    inner: rtrb::Producer<f32>,
    dropped: u64,
}

/// Consumer endpoint of a single-producer, single-consumer `f32` ring buffer.
pub struct SampleConsumer {
    inner: rtrb::Consumer<f32>,
}

/// Allocates a lock-free SPSC `f32` ring buffer holding up to `capacity` samples.
pub fn sample_ring_buffer(capacity: usize) -> (SampleProducer, SampleConsumer) {
    let (inner_producer, inner_consumer) = rtrb::RingBuffer::new(capacity);
    (
        SampleProducer {
            inner: inner_producer,
            dropped: 0,
        },
        SampleConsumer {
            inner: inner_consumer,
        },
    )
}

impl SampleProducer {
    /// Pushes as many leading samples from `data` as fit without blocking.
    ///
    /// Returns the number of samples written; any remaining samples are counted
    /// in [`SampleProducer::dropped`].
    pub fn push_slice(&mut self, data: &[f32]) -> usize {
        let to_write = data.len().min(self.inner.slots());
        let written = if to_write > 0 {
            match self.inner.write_chunk_uninit(to_write) {
                Ok(chunk) => chunk.fill_from_iter(data[..to_write].iter().copied()),
                Err(_) => 0,
            }
        } else {
            0
        };
        let overflow = (data.len() - written) as u64;
        self.dropped = self.dropped.saturating_add(overflow);
        written
    }

    /// Returns the cumulative count of samples dropped due to a full buffer.
    #[inline]
    pub fn dropped(&self) -> u64 {
        self.dropped
    }
}

impl SampleConsumer {
    /// Pops up to `out.len()` available samples into `out` without blocking.
    ///
    /// Returns the number of samples written into `out`.
    pub fn pop_slice(&mut self, out: &mut [f32]) -> usize {
        let to_read = out.len().min(self.inner.slots());
        if to_read == 0 {
            return 0;
        }
        match self.inner.read_chunk(to_read) {
            Ok(chunk) => {
                let (first, second) = chunk.as_slices();
                out[..first.len()].copy_from_slice(first);
                out[first.len()..first.len() + second.len()].copy_from_slice(second);
                chunk.commit_all();
                to_read
            }
            Err(_) => 0,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn push_and_pop_preserves_order_and_handles_wraparound() {
        let (mut tx, mut rx) = sample_ring_buffer(8);
        assert_eq!(tx.push_slice(&[1.0, 2.0, 3.0, 4.0, 5.0]), 5);
        assert_eq!(tx.dropped(), 0);

        let mut out = [0.0_f32; 3];
        assert_eq!(rx.pop_slice(&mut out), 3);
        assert_eq!(out, [1.0, 2.0, 3.0]);

        // Wraps past the end of the 8-slot backing buffer.
        assert_eq!(tx.push_slice(&[6.0, 7.0, 8.0, 9.0, 10.0, 11.0]), 6);
        assert_eq!(tx.dropped(), 0);

        let mut rest = [0.0_f32; 10];
        assert_eq!(rx.pop_slice(&mut rest), 8);
        assert_eq!(&rest[..8], &[4.0, 5.0, 6.0, 7.0, 8.0, 9.0, 10.0, 11.0]);
        assert_eq!(rx.pop_slice(&mut rest), 0);
    }

    #[test]
    fn overflow_tracks_dropped_samples() {
        let (mut tx, mut rx) = sample_ring_buffer(4);
        assert_eq!(tx.push_slice(&[1.0, 2.0, 3.0, 4.0, 5.0, 6.0]), 4);
        assert_eq!(tx.dropped(), 2);

        assert_eq!(tx.push_slice(&[7.0]), 0);
        assert_eq!(tx.dropped(), 3);

        let mut out = [0.0_f32; 4];
        assert_eq!(rx.pop_slice(&mut out), 4);
        assert_eq!(out, [1.0, 2.0, 3.0, 4.0]);
    }

    #[test]
    fn empty_slices_and_zero_capacity_are_safe() {
        let (mut tx, mut rx) = sample_ring_buffer(0);
        assert_eq!(tx.push_slice(&[1.0, 2.0]), 0);
        assert_eq!(tx.dropped(), 2);
        let mut out = [0.0_f32; 2];
        assert_eq!(rx.pop_slice(&mut out), 0);
        assert_eq!(tx.push_slice(&[]), 0);
        assert_eq!(rx.pop_slice(&mut []), 0);
    }
}
