// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
pub fn terminal_task_state_absorbing(
  state : Int32,
  next_state : Int32,
) -> Bool where {
  proof_require: (state == 3 || state == 4 || state == 5 || state == 6) &&
  next_state >= 0 &&
  next_state <= 7,
  proof_ensure: res => !res,
} {
  if state == 3 || state == 4 || state == 5 || state == 6 {
    false
  } else {
    next_state >= 0 && next_state <= 7
  }
}

///|
pub fn artifact_chunk_append_monotonic(
  len : Int32,
  delta : Int32,
) -> Int32 where {
  proof_require: len >= 0 && delta >= 0 && len <= 1048576 && delta <= 1048576,
  proof_ensure: res => res == len + delta && res >= len,
} {
  len + delta
}

///|
pub fn push_retry_budget_bounded(
  attempt : Int32,
  max_retries : Int32,
) -> Int32 where {
  proof_require: attempt >= 0 &&
  max_retries >= 0 &&
  attempt <= max_retries &&
  max_retries <= 100,
  proof_ensure: res => res >= 0 && res <= max_retries,
} {
  if attempt < max_retries {
    attempt + 1
  } else {
    max_retries
  }
}

///|
pub fn stream_event_seq_monotonic(
  seq : Int32,
) -> Int32 where {
  proof_require: seq >= 0 && seq < 2147483647,
  proof_ensure: res => res == seq + 1 && res > seq,
} {
  seq + 1
}
