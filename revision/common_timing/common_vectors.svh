// Shared deterministic signed input/filter generator (exact match to scripts/check_fact_output.py)
function automatic int unsigned u32_mask(input longint unsigned v);
  return int'(v & 64'hFFFF_FFFF);
endfunction

function automatic int signed bounded_hash_common(
  input int idx,
  input int ch,
  input int co,
  input int salt,
  input int bound
);
  int pos_bound;
  int span;
  int unsigned v;
  longint unsigned tmp;
  begin
    pos_bound = bound - 1;
    span = bound + pos_bound + 1;
    v = 32'h4D595DF4
        ^ u32_mask(longint'(idx) * 64'd1103515245)
        ^ u32_mask(longint'(ch) * 64'd2654435761)
        ^ u32_mask(longint'(co + 1) * 64'd1597334677)
        ^ u32_mask(longint'(salt) * 64'd2246822519);
    tmp = longint'(v ^ (v >> 16)) * 64'd2246822519;
    v = u32_mask(tmp);
    tmp = longint'(v ^ (v >> 13)) * 64'd3266489917;
    v = u32_mask(tmp);
    v = v ^ (v >> 16);
    return int'(v % span) - bound;
  end
endfunction

function automatic int signed gen_sample_x(
  input int idx,
  input int ch,
  input int block_id,
  input int bound
);
  // Pattern 6 deterministic hash; block_id shifts idx by block_id * 512 for multi-block OLA
  return bounded_hash_common(idx + (block_id * 512), ch, 0, 17 + 6 * 193, bound);
endfunction

function automatic int signed gen_sample_h(
  input int idx,
  input int ch,
  input int co,
  input int nh,
  input int bound
);
  if (idx >= nh) return 0;
  return bounded_hash_common(idx, ch, co, 91 + 6 * 389, bound);
endfunction
