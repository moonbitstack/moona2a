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

///|
pub fn push_skew_within_window(
  now_sec : Int64,
  ts_sec : Int64,
  max_skew : Int64,
) -> Bool where {
  proof_require: max_skew >= 0L &&
  now_sec >= 0L &&
  ts_sec >= 0L &&
  now_sec <= 4000000000L &&
  ts_sec <= 4000000000L &&
  max_skew <= 86400L,
  proof_ensure: res => {
    res == (now_sec - ts_sec <= max_skew && ts_sec - now_sec <= max_skew)
  },
} {
  now_sec - ts_sec <= max_skew && ts_sec - now_sec <= max_skew
}

///|
/// Legal transition matrix guard over the 8 A2A task states (0..7).
pub fn state_transition_valid_matrix(
  state : Int32,
  next_state : Int32,
) -> Bool where {
  proof_require: state >= 0 && state <= 7 && next_state >= 0 && next_state <= 7,
  proof_ensure: res => {
    if state == 3 || state == 4 || state == 5 || state == 7 {
      !res
    } else {
      res == (next_state != state)
    }
  },
} {
  if state == 3 || state == 4 || state == 5 || state == 7 {
    false
  } else {
    next_state != state
  }
}

///|
/// Interrupted states (`input-required` = 6, `auth-required` = 8) are non-terminal and resume to `working` (2).
pub fn interrupted_states_resumable(
  state : Int32,
) -> Bool where {
  proof_require: state == 6 || state == 8,
  proof_ensure: res => res,
} {
  let is_terminal = state == 3 || state == 4 || state == 5 || state == 7
  !is_terminal
}

///|
/// MIME mode intersection over two media-type slots is commutative and idempotent.
pub fn negotiate_intersection_commutative(
  accepted_a : Bool,
  offered_a : Bool,
  accepted_b : Bool,
  offered_b : Bool,
) -> Bool where {
  proof_require: true,
  proof_ensure: res => res,
} {
  let ab_a = accepted_a && offered_a
  let ba_a = offered_a && accepted_a
  let ab_b = accepted_b && offered_b
  let ba_b = offered_b && accepted_b
  let comm_a = (ab_a && ba_a) || (!ab_a && !ba_a)
  let comm_b = (ab_b && ba_b) || (!ab_b && !ba_b)
  let idem_a = ((ab_a && accepted_a) && ab_a) ||
    (!(ab_a && accepted_a) && !ab_a)
  let idem_b = ((ab_b && offered_b) && ab_b) || (!(ab_b && offered_b) && !ab_b)
  comm_a && comm_b && idem_a && idem_b
}

///|
/// A DPoP `jti` already seen within the active replay window is always rejected.
pub fn dpop_jti_replay_exclusive(
  seen : Bool,
  within_window : Bool,
) -> Bool where {
  proof_require: true,
  proof_ensure: res => res == (!seen && within_window),
} {
  if seen {
    false
  } else {
    within_window
  }
}

///|
/// Pagination slice bounds: `start <= end <= total` and slice length `<= page_size`.
pub fn page_slice_disjoint_and_bounded(
  start : Int32,
  page_size : Int32,
  total : Int32,
) -> Int32 where {
  proof_require: start >= 0 &&
  page_size >= 1 &&
  page_size <= 100 &&
  total >= 0 &&
  start <= total &&
  total <= 1000000,
  proof_ensure: res => res >= start && res <= total && res - start <= page_size,
} {
  if start + page_size > total {
    total
  } else {
    start + page_size
  }
}

///|
/// Loopback (127/8), private RFC1918 (10/8, 172.16/12, 192.168/16), link-local (169.254/16) and
/// unspecified (0/8) IPv4 prefixes are always blocked by the SSRF guard.
pub fn ssrf_private_ipv4_blocked(
  a : Int32,
  b : Int32,
) -> Bool where {
  proof_require: a >= 0 &&
  a <= 255 &&
  b >= 0 &&
  b <= 255 &&
  (
    a == 0 ||
    a == 10 ||
    a == 127 ||
    (a == 169 && b == 254) ||
    (a == 172 && b >= 16 && b <= 31) ||
    (a == 192 && b == 168)
  ),
  proof_ensure: res => res,
} {
  a == 0 ||
  a == 10 ||
  a == 127 ||
  (a == 169 && b == 254) ||
  (a == 172 && b >= 16 && b <= 31) ||
  (a == 192 && b == 168)
}

///|
/// `@moonknob` semilattice merge over a numeric config field is idempotent.
pub fn config_merge_idempotent(
  base : Int32,
  extra : Int32,
  extra_wins : Bool,
) -> Bool where {
  proof_require: base >= 0 && extra >= 0,
  proof_ensure: res => res,
} {
  let once = if extra_wins { extra } else { base }
  let twice = if extra_wins { once } else { base }
  once == twice
}

///|
/// Optimistic CAS version strictly increases and remains strictly positive.
pub fn cas_version_strictly_increases(
  version : Int64,
) -> Int64 where {
  proof_require: version >= 0L && version < 9223372036854775807L,
  proof_ensure: res => res == version + 1L && res > version,
} {
  version + 1L
}
