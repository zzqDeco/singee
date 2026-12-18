//! Verifies zero heap allocations on real-time audio helper and ring-buffer paths.

use std::alloc::{GlobalAlloc, Layout, System};
use std::cell::Cell;
use std::hint::black_box;

use singee_audio::infra::rt::{singee_rt_clamp_sample, singee_rt_soft_limit_export};
use singee_core_shared::ringbuf::sample_ring_buffer;

thread_local! {
    static COUNTING: Cell<bool> = const { Cell::new(false) };
    static ALLOC_COUNT: Cell<usize> = const { Cell::new(0) };
}

struct CountingAllocator;

#[global_allocator]
static ALLOCATOR: CountingAllocator = CountingAllocator;

#[inline]
fn record_alloc() {
    let _ = COUNTING.try_with(|active| {
        if active.get() {
            let _ = ALLOC_COUNT.try_with(|count| count.set(count.get().saturating_add(1)));
        }
    });
}

unsafe impl GlobalAlloc for CountingAllocator {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        record_alloc();
        unsafe { System.alloc(layout) }
    }

    unsafe fn alloc_zeroed(&self, layout: Layout) -> *mut u8 {
        record_alloc();
        unsafe { System.alloc_zeroed(layout) }
    }

    unsafe fn realloc(&self, ptr: *mut u8, layout: Layout, new_size: usize) -> *mut u8 {
        record_alloc();
        unsafe { System.realloc(ptr, layout, new_size) }
    }

    unsafe fn dealloc(&self, ptr: *mut u8, layout: Layout) {
        unsafe { System.dealloc(ptr, layout) }
    }
}

fn count_allocs<F: FnOnce()>(f: F) -> usize {
    ALLOC_COUNT.with(|c| c.set(0));
    COUNTING.with(|a| a.set(true));
    f();
    COUNTING.with(|a| a.set(false));
    ALLOC_COUNT.with(Cell::get)
}

#[test]
fn rt_ring_buffer_and_limiters_perform_zero_heap_allocations() {
    // Sanity-check that the counting allocator observes real heap allocations.
    let probe = count_allocs(|| {
        let boxed = black_box(Box::new([1.0_f32; 16]));
        drop(boxed);
    });
    assert!(probe >= 1, "expected CountingAllocator to observe Box::new");

    let (mut producer, mut consumer) = sample_ring_buffer(256);
    let mut input = [0.0_f32; 192];
    for (idx, slot) in input.iter_mut().enumerate() {
        *slot = ((idx as f32) - 96.0) / 48.0;
    }
    let mut output = [0.0_f32; 192];

    let mut total_pushed = 0usize;
    let mut total_popped = 0usize;
    let mut checksum = 0.0_f32;

    let allocs = count_allocs(|| {
        for _ in 0..32 {
            total_pushed += producer.push_slice(&input);
            total_pushed += producer.push_slice(&input);
            let popped = consumer.pop_slice(&mut output);
            total_popped += popped;
            for &sample in &output[..popped] {
                checksum += singee_rt_clamp_sample(sample);
                checksum += singee_rt_soft_limit_export(sample * 2.0);
            }
        }
        checksum += singee_rt_clamp_sample(f32::NAN);
        checksum += singee_rt_clamp_sample(f32::INFINITY);
        checksum += singee_rt_soft_limit_export(f32::NAN);
        checksum += singee_rt_soft_limit_export(f32::NEG_INFINITY);
    });

    assert_eq!(allocs, 0, "RT path performed {allocs} heap allocation(s)");
    assert!(total_pushed > 0);
    assert!(total_popped > 0);
    assert!(producer.dropped() > 0);
    assert!(black_box(checksum).is_finite());
}
