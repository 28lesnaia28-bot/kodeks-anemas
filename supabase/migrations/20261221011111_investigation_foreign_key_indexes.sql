-- Supporting indexes for foreign-key lookups in investigation tables.
create index if not exists idx_cipher_completions_puzzle_id
  on public.cipher_completions(puzzle_id);
create index if not exists idx_npc_interrogations_npc_id
  on public.npc_interrogations(npc_id);
create index if not exists idx_oracle_attempts_puzzle_id
  on public.oracle_attempts(puzzle_id);
