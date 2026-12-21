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

-- Daily Oracle content (answers are SHA-256 hashes; plaintext answers never leave this migration).
insert into public.oracle_puzzles (id, question, answer_hash, reward) values
('oracle_01','Какие ворота на юго-западе Константинополя связаны с преданием о возвращении императора?','de8c4309a6125213db9df10093ebb535f52b19576eb49e0be32a304c0d2c75d1','{"candle":20}'),
('oracle_02','Как назывался залив у стен Константинополя, который защищал бухту?','afe9a0fe32613c7af10dd3ee1b726e112b009ad95fd5370f329463e833f8a612','{"candle":20}'),
('oracle_03','Как обычно называют главный храм Константинополя, посвящённый Премудрости Божией?','44ef40dee13dbaf070f76b5e63e81dbd71fd78b3045d5076e960b95f14a064fd','{"candle":20}'),
('oracle_04','Какую фамилию носила последняя правившая династия Византии?','aae8fb727864b1b7f2afde076755f188b7299036545a8acf04acdd91564fe896','{"candle":20}'),
('oracle_05','Как звали османского султана, осаждавшего Константинополь в 1453 году?','60cdfa0ab1591edd42bddb2bcdead1e75bed7808dfa4df7be798eee7743fd4e0','{"candle":20}'),
('oracle_06','Как звали последнего византийского императора, павшего при обороне города?','b87f71112cbb989eeeadebd8e1636045068540841de191a471c8f5127caca5a4','{"candle":20}'),
('oracle_07','Какой материал использовали для страниц рукописей, если это была обработанная кожа?','199eedd43ecad967c919a530a11fce26710aa4eaf49bf6725097f434844f7e7b','{"candle":20}'),
('oracle_08','Как назывался найденный в игре таинственный манускрипт?','a3027cf82675ffd2928ca132b86cec3fd8c160e2d8475d00674db74a640f963e','{"candle":20}'),
('oracle_09','Какую фамилию носил византийский учёный и чиновник, в чьей роли игрок ведёт расследование?','bd11a1ddb3d5687dec5c4c1297e876e2805c459e6eb34b586f61d8953e0d1093','{"candle":20}'),
('oracle_10','Как назывался пролив, соединяющий Чёрное и Мраморное моря?','a4667e9240665cf8c736e562e75e2f1ceed9646a8b7c8d8596def7df9e03fa88','{"candle":20}')
on conflict (id) do nothing;

create or replace function public.scriptorium_spend_candle(p_user_id bigint, p_amount integer, p_reason text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare current_state jsonb; current_candle integer;
begin
  if p_amount < 1 or p_amount > 10 then raise exception 'invalid_amount'; end if;
  insert into public.player_game_state(user_id, book_id, state)
  values (p_user_id, 'anemas', '{"candle":100}'::jsonb)
  on conflict (user_id, book_id) do nothing;
  select state into current_state from public.player_game_state
  where user_id=p_user_id and book_id='anemas' for update;
  current_candle := greatest(0, least(100, coalesce((current_state->>'candle')::integer,100)));
  if current_candle < p_amount then return jsonb_build_object('ok',false,'candle',current_candle); end if;
  current_candle := current_candle - p_amount;
  current_state := jsonb_set(current_state,'{candle}',to_jsonb(current_candle),true);
  if current_candle=0 and coalesce((current_state->>'dark_clues')::boolean,false)=false then
    current_state := jsonb_set(current_state,'{suspicion}',to_jsonb(least(100,coalesce((current_state->>'suspicion')::integer,0)+10)),true);
  end if;
  current_state := jsonb_set(current_state,'{dark_clues}',to_jsonb(current_candle=0),true);
  current_state := jsonb_set(current_state,'{last_candle_reason}',to_jsonb(left(coalesce(p_reason,'action'),40)),true);
  update public.player_game_state set state=current_state, updated_at=now()
  where user_id=p_user_id and book_id='anemas';
  return jsonb_build_object('ok',true,'candle',current_candle,'dark_clues',current_candle=0,'suspicion',coalesce((current_state->>'suspicion')::integer,0));
end $$;

create or replace function public.scriptorium_answer_oracle(p_user_id bigint, p_puzzle_date date, p_puzzle_id text, p_answer_hash text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare expected_hash text; reward_data jsonb; current_state jsonb; current_candle integer; is_right boolean;
begin
  select answer_hash,reward into expected_hash,reward_data from public.oracle_puzzles
  where id=p_puzzle_id and active=true;
  if expected_hash is null then raise exception 'puzzle_not_found'; end if;
  is_right := (expected_hash = p_answer_hash);
  insert into public.oracle_attempts(user_id,puzzle_date,puzzle_id,is_correct,reward_granted)
  values(p_user_id,p_puzzle_date,p_puzzle_id,is_right,is_right)
  on conflict (user_id,puzzle_date) do nothing;
  if not found then return jsonb_build_object('ok',false,'already_used',true); end if;
  if is_right then
    insert into public.player_game_state(user_id,book_id,state)
    values(p_user_id,'anemas','{"candle":100}'::jsonb)
    on conflict(user_id,book_id) do nothing;
    select state into current_state from public.player_game_state
    where user_id=p_user_id and book_id='anemas' for update;
    current_candle := greatest(0,least(100,coalesce((current_state->>'candle')::integer,100)));
    current_candle := least(100,current_candle + coalesce((reward_data->>'candle')::integer,20));
    current_state := jsonb_set(current_state,'{candle}',to_jsonb(current_candle),true);
    update public.player_game_state set state=current_state,updated_at=now()
    where user_id=p_user_id and book_id='anemas';
    insert into public.reward_ledger(user_id,source,source_id,reward)
    values(p_user_id,'oracle',p_puzzle_date::text,reward_data)
    on conflict(user_id,source,source_id) do nothing;
    return jsonb_build_object('ok',true,'correct',true,'reward',reward_data,'candle',current_candle);
  end if;
  return jsonb_build_object('ok',true,'correct',false);
end $$;

revoke all on function public.scriptorium_spend_candle(bigint,integer,text) from public, anon, authenticated;
revoke all on function public.scriptorium_answer_oracle(bigint,date,text,text) from public, anon, authenticated;
grant execute on function public.scriptorium_spend_candle(bigint,integer,text) to service_role;
grant execute on function public.scriptorium_answer_oracle(bigint,date,text,text) to service_role;

create or replace function public.scriptorium_qualify_referral(p_invitee_id bigint)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare referrer bigint; seal_name text; inviter_state jsonb; invitee_state jsonb;
begin
  update public.referrals set status='qualified', qualified_at=now()
  where invitee_id=p_invitee_id and status='started'
  returning referrer_id into referrer;
  if referrer is null then return jsonb_build_object('ok',true,'already_qualified',true); end if;

  seal_name := (array['scribe_eye','truth_ink','chronograph'])[1 + floor(random()*3)::integer];

  insert into public.player_game_state(user_id,book_id,state)
  values(referrer,'anemas','{"candle":100,"wax":0,"seals":{}}'::jsonb)
  on conflict(user_id,book_id) do nothing;
  select state into inviter_state from public.player_game_state
  where user_id=referrer and book_id='anemas' for update;
  inviter_state := jsonb_set(inviter_state,'{wax}',to_jsonb(coalesce((inviter_state->>'wax')::integer,0)+1),true);
  inviter_state := jsonb_set(inviter_state,'{seals}',coalesce(inviter_state->'seals','{}'::jsonb),true);
  inviter_state := jsonb_set(inviter_state,array['seals',seal_name],to_jsonb(least(3,coalesce((inviter_state->'seals'->>seal_name)::integer,0)+1)),true);
  update public.player_game_state set state=inviter_state,updated_at=now()
  where user_id=referrer and book_id='anemas';

  insert into public.player_game_state(user_id,book_id,state)
  values(p_invitee_id,'anemas','{"candle":100,"wax":0}'::jsonb)
  on conflict(user_id,book_id) do nothing;
  select state into invitee_state from public.player_game_state
  where user_id=p_invitee_id and book_id='anemas' for update;
  invitee_state := jsonb_set(invitee_state,'{wax}',to_jsonb(coalesce((invitee_state->>'wax')::integer,0)+1),true);
  update public.player_game_state set state=invitee_state,updated_at=now()
  where user_id=p_invitee_id and book_id='anemas';

  insert into public.reward_ledger(user_id,source,source_id,reward)
  values(referrer,'referral',p_invitee_id::text,jsonb_build_object('wax',1,'seal',seal_name))
  on conflict(user_id,source,source_id) do nothing;
  insert into public.reward_ledger(user_id,source,source_id,reward)
  values(p_invitee_id,'referral_welcome',p_invitee_id::text,'{"wax":1}'::jsonb)
  on conflict(user_id,source,source_id) do nothing;

  update public.referrals set status='rewarded',rewarded_at=now()
  where invitee_id=p_invitee_id;
  return jsonb_build_object('ok',true,'rewarded',true,'seal',seal_name);
end $$;

revoke all on function public.scriptorium_qualify_referral(bigint) from public, anon, authenticated;
grant execute on function public.scriptorium_qualify_referral(bigint) to service_role;


-- Preserve the legacy progress table but move all client access behind the
-- Telegram-verified Flask API. The old permissive policies are no longer needed.
drop policy if exists "Allow anon all" on public.player_progress;
drop policy if exists "Allow authenticated all" on public.player_progress;
revoke all on table public.player_progress from anon, authenticated;
grant select, insert, update, delete on table public.player_progress to service_role;

-- New game tables are server-only. Explicit grants are required on projects
-- where automatic Data API exposure of newly created tables is disabled.
revoke all on table public.player_game_state, public.clue_links,
  public.oracle_puzzles, public.oracle_attempts, public.cipher_puzzles,
  public.cipher_completions, public.npc_profiles, public.npc_interrogations,
  public.referrals, public.reward_ledger from anon, authenticated;
grant select, insert, update, delete on table public.player_game_state,
  public.clue_links, public.oracle_puzzles, public.oracle_attempts,
  public.cipher_puzzles, public.cipher_completions, public.npc_profiles,
  public.npc_interrogations, public.referrals, public.reward_ledger to service_role;
grant usage, select on sequence public.clue_links_id_seq, public.reward_ledger_id_seq to service_role;
revoke all on sequence public.clue_links_id_seq, public.reward_ledger_id_seq from anon, authenticated;
