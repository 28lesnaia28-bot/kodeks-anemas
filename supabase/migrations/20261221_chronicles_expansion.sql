-- Скрипторий · расширение игровых систем
-- Безопасное расширение: существующая player_progress не изменяется.
create table if not exists public.player_game_state (
  user_id bigint not null,
  book_id text not null default 'anemas',
  state jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now(),
  primary key (user_id, book_id)
);

create table if not exists public.clue_links (
  id bigserial primary key,
  clue_a_id text not null,
  clue_b_id text not null,
  result_text text not null,
  unlocks_branch text,
  unique (clue_a_id, clue_b_id)
);

create table if not exists public.oracle_puzzles (
  id text primary key,
  question text not null,
  answer_hash text not null,
  reward jsonb not null default '{}'::jsonb,
  active boolean not null default true
);

create table if not exists public.oracle_attempts (
  user_id bigint not null,
  puzzle_date date not null,
  puzzle_id text not null references public.oracle_puzzles(id),
  is_correct boolean not null default false,
  reward_granted boolean not null default false,
  created_at timestamptz not null default now(),
  primary key (user_id, puzzle_date)
);

create table if not exists public.cipher_puzzles (
  id text primary key,
  ciphertext text not null,
  alphabet text not null,
  shift integer not null check (shift between 1 and 25),
  clue_reward text,
  active boolean not null default true
);

create table if not exists public.cipher_completions (
  user_id bigint not null,
  puzzle_id text not null references public.cipher_puzzles(id),
  completed_at timestamptz not null default now(),
  primary key (user_id, puzzle_id)
);

create table if not exists public.npc_profiles (
  id text primary key,
  hidden_type text not null check (hidden_type in ('fearful','greedy','religious')),
  correct_tone text not null check (correct_tone in ('pressure','bribe','scripture')),
  reward_clue text,
  false_clue text,
  reward_text text not null,
  failure_text text not null
);

create table if not exists public.npc_interrogations (
  user_id bigint not null,
  npc_id text not null references public.npc_profiles(id),
  tone text not null,
  outcome text not null,
  created_at timestamptz not null default now(),
  primary key (user_id, npc_id)
);

create table if not exists public.referrals (
  invitee_id bigint primary key,
  referrer_id bigint not null,
  status text not null default 'started' check (status in ('started','qualified','rewarded')),
  qualified_at timestamptz,
  rewarded_at timestamptz,
  created_at timestamptz not null default now(),
  check (invitee_id <> referrer_id)
);

create table if not exists public.reward_ledger (
  id bigserial primary key,
  user_id bigint not null,
  source text not null,
  source_id text not null,
  reward jsonb not null,
  created_at timestamptz not null default now(),
  unique (user_id, source, source_id)
);

create index if not exists idx_player_game_state_updated on public.player_game_state(updated_at desc);
create index if not exists idx_referrals_referrer on public.referrals(referrer_id);

-- Доступ к новым таблицам только через Flask API с service-role key.
alter table public.player_game_state enable row level security;
alter table public.clue_links enable row level security;
alter table public.oracle_puzzles enable row level security;
alter table public.oracle_attempts enable row level security;
alter table public.cipher_puzzles enable row level security;
alter table public.cipher_completions enable row level security;
alter table public.npc_profiles enable row level security;
alter table public.npc_interrogations enable row level security;
alter table public.referrals enable row level security;
alter table public.reward_ledger enable row level security;

-- Seed puzzles are added in a separate content seed after finalizing Russian wording.
