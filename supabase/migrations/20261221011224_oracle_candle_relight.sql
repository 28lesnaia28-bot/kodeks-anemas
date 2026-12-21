create or replace function public.scriptorium_answer_oracle(
  p_user_id bigint, p_puzzle_date date, p_puzzle_id text, p_answer_hash text
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  expected_hash text;
  reward_data jsonb;
  current_state jsonb;
  current_candle integer;
  is_right boolean;
begin
  select answer_hash,reward into expected_hash,reward_data
  from public.oracle_puzzles where id=p_puzzle_id and active=true;
  if expected_hash is null then raise exception 'puzzle_not_found'; end if;

  is_right := (expected_hash = p_answer_hash);
  insert into public.oracle_attempts(user_id,puzzle_date,puzzle_id,is_correct,reward_granted)
  values(p_user_id,p_puzzle_date,p_puzzle_id,is_right,is_right)
  on conflict(user_id,puzzle_date) do nothing;
  if not found then return jsonb_build_object('ok',false,'already_used',true); end if;

  if is_right then
    insert into public.player_game_state(user_id,book_id,state)
    values(p_user_id,'anemas','{"candle":100}'::jsonb)
    on conflict(user_id,book_id) do nothing;
    select state into current_state from public.player_game_state
    where user_id=p_user_id and book_id='anemas' for update;

    current_candle := greatest(0,least(100,coalesce((current_state->>'candle')::integer,100)));
    current_candle := least(100,current_candle+coalesce((reward_data->>'candle')::integer,20));
    current_state := jsonb_set(current_state,'{candle}',to_jsonb(current_candle),true);
    current_state := jsonb_set(current_state,'{dark_clues}',to_jsonb(current_candle=0),true);
    update public.player_game_state set state=current_state,updated_at=now()
    where user_id=p_user_id and book_id='anemas';

    insert into public.reward_ledger(user_id,source,source_id,reward)
    values(p_user_id,'oracle',p_puzzle_date::text,reward_data)
    on conflict(user_id,source,source_id) do nothing;

    return jsonb_build_object('ok',true,'correct',true,'reward',reward_data,
      'candle',current_candle,'dark_clues',current_candle=0);
  end if;
  return jsonb_build_object('ok',true,'correct',false);
end $$;

revoke all on function public.scriptorium_answer_oracle(bigint,date,text,text) from public,anon,authenticated;
grant execute on function public.scriptorium_answer_oracle(bigint,date,text,text) to service_role;
