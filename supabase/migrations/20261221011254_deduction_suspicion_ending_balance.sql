create or replace function public.scriptorium_link_clues(p_user_id bigint,p_clue_a text,p_clue_b text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  a text; b text; clue_a_label text; clue_b_label text; pair record; pair_found boolean := false;
  game_state jsonb; links jsonb; branch_name text; clue_label text; spend_result jsonb;
begin
  if p_clue_a=p_clue_b then return jsonb_build_object('ok',false,'message','Нужны две разные улики.'); end if;
  a := least(p_clue_a,p_clue_b); b := greatest(p_clue_a,p_clue_b);
  clue_a_label := case a
    when 'WAX' then 'Воск на изломе и надрезанное звено цепи'
    when 'SEAL' then 'Печать с императорским вензелем'
    when 'FAKE' then 'Подделка: слишком свежий пергамент'
    when 'GLOVE' then 'След тяжёлой перчатки'
    when 'CIPHER' then 'Записка с шифром на латыни и греческом'
    when 'WITNESS' then 'Слова сторожа у Золотых ворот' else null end;
  clue_b_label := case b
    when 'WAX' then 'Воск на изломе и надрезанное звено цепи'
    when 'SEAL' then 'Печать с императорским вензелем'
    when 'FAKE' then 'Подделка: слишком свежий пергамент'
    when 'GLOVE' then 'След тяжёлой перчатки'
    when 'CIPHER' then 'Записка с шифром на латыни и греческом'
    when 'WITNESS' then 'Слова сторожа у Золотых ворот' else null end;
  if clue_a_label is null or clue_b_label is null then
    return jsonb_build_object('ok',false,'message','Эти улики нельзя связать.');
  end if;
  if not exists(select 1 from public.player_progress p where p.user_id=p_user_id and p.book_id='anemas'
    and coalesce(p.clues,'[]'::jsonb) @> jsonb_build_array(clue_a_label))
  or not exists(select 1 from public.player_progress p where p.user_id=p_user_id and p.book_id='anemas'
    and coalesce(p.clues,'[]'::jsonb) @> jsonb_build_array(clue_b_label)) then
    return jsonb_build_object('ok',false,'message','Сначала найди обе улики в расследовании.');
  end if;
  select * into pair from public.clue_links where clue_a_id=a and clue_b_id=b;
  pair_found := found;
  insert into public.player_game_state(user_id,book_id,state)
  values(p_user_id,'anemas','{"candle":100,"completed_links":[],"branchesDone":{}}')
  on conflict(user_id,book_id) do nothing;
  select state into game_state from public.player_game_state
  where user_id=p_user_id and book_id='anemas' for update;
  links := coalesce(game_state->'completed_links','[]'::jsonb);
  if links @> jsonb_build_array(a||'+'||b) then
    return jsonb_build_object('ok',true,'already_done',true,'message','Эта связь уже занесена в архив.');
  end if;
  if not pair_found then
    spend_result := public.scriptorium_spend_candle(p_user_id,2,'wrong_deduction');
    if not coalesce((spend_result->>'ok')::boolean,false) then
      return jsonb_build_object('ok',false,'message','Связь не сходится. Свеча уже погасла.');
    end if;
    select state into game_state from public.player_game_state
    where user_id=p_user_id and book_id='anemas' for update;
    game_state := jsonb_set(game_state,'{suspicion}',
      to_jsonb(least(100,coalesce((game_state->>'suspicion')::integer,0)+2)),true);
    update public.player_game_state set state=game_state,updated_at=now()
    where user_id=p_user_id and book_id='anemas';
    return jsonb_build_object('ok',false,'wrong',true,'candle',spend_result->'candle',
      'suspicion',game_state->'suspicion','message','Связь не сходится. Нить распалась.');
  end if;
  links := links || jsonb_build_array(a||'+'||b);
  game_state := jsonb_set(game_state,'{completed_links}',links,true);
  branch_name := pair.unlocks_branch;
  if branch_name is not null then
    game_state := jsonb_set(game_state,'{branchesDone}',coalesce(game_state->'branchesDone','{}'::jsonb),true);
    game_state := jsonb_set(game_state,array['branchesDone',branch_name],'true'::jsonb,true);
  end if;
  clue_label := case pair.reward_clue_id
    when 'WAX' then 'Воск на изломе и надрезанное звено цепи'
    when 'SEAL' then 'Печать с императорским вензелем'
    when 'FAKE' then 'Подделка: слишком свежий пергамент'
    when 'GLOVE' then 'След тяжёлой перчатки'
    when 'CIPHER' then 'Записка с шифром на латыни и греческом'
    when 'WITNESS' then 'Слова сторожа у Золотых ворот' else null end;
  if clue_label is not null or branch_name is not null then
    update public.player_progress p set
      clues = case when clue_label is null then coalesce(p.clues,'[]'::jsonb)
        when coalesce(p.clues,'[]'::jsonb) @> jsonb_build_array(clue_label) then coalesce(p.clues,'[]'::jsonb)
        else coalesce(p.clues,'[]'::jsonb) || jsonb_build_array(clue_label) end,
      branches_done = case when branch_name is null then coalesce(p.branches_done,'{}'::jsonb)
        else jsonb_set(coalesce(p.branches_done,'{}'::jsonb),array[branch_name],'true'::jsonb,true) end,
      updated_at=now()
    where p.user_id=p_user_id and p.book_id='anemas';
  end if;
  update public.player_game_state set state=game_state,updated_at=now()
  where user_id=p_user_id and book_id='anemas';
  return jsonb_build_object('ok',true,'correct',true,'message',pair.result_text,'unlocks_branch',branch_name);
end $$;

create or replace function public.scriptorium_resolve_ending(p_user_id bigint)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare game_state jsonb; emperor integer; church_trust integer; conspiracy integer;
  suspicion integer; candle integer; ending_key text; clues jsonb; branches jsonb;
begin
  insert into public.player_game_state(user_id,book_id,state)
  values(p_user_id,'anemas','{"candle":100,"trust":{}}') on conflict(user_id,book_id) do nothing;
  select state into game_state from public.player_game_state
  where user_id=p_user_id and book_id='anemas' for update;
  select p.clues,p.branches_done into clues,branches from public.player_progress p
  where p.user_id=p_user_id and p.book_id='anemas';
  emperor := coalesce((game_state->'trust'->>'palaiologos')::integer,0);
  church_trust := coalesce((game_state->'trust'->>'church')::integer,0);
  conspiracy := coalesce((game_state->'trust'->>'conspirators')::integer,0);
  suspicion := coalesce((game_state->>'suspicion')::integer,0);
  candle := coalesce((game_state->>'candle')::integer,100);
  ending_key := game_state->>'ending';
  if ending_key is null then
    if suspicion>=35 or (candle=0 and emperor<0 and church_trust<0) then
      ending_key := 'scribe_madness';
    elsif emperor>=10 and church_trust>=5 and coalesce((branches->>'gate')::boolean,false) then
      ending_key := 'city_rescue';
    elsif conspiracy>=10 and coalesce(clues,'[]'::jsonb) @> jsonb_build_array('Записка с шифром на латыни и греческом') then
      ending_key := 'secret_treaty';
    else
      ending_key := 'ashes_manuscripts';
    end if;
    game_state := jsonb_set(game_state,'{ending}',to_jsonb(ending_key),true);
    game_state := jsonb_set(game_state,'{ending_at}',to_jsonb(now()),true);
    update public.player_game_state set state=game_state,updated_at=now()
    where user_id=p_user_id and book_id='anemas';
  end if;
  return jsonb_build_object('ok',true,'ending',ending_key,
    'trust',jsonb_build_object('palaiologos',emperor,'church',church_trust,'conspirators',conspiracy));
end $$;

revoke all on function public.scriptorium_link_clues(bigint,text,text) from public,anon,authenticated;
grant execute on function public.scriptorium_link_clues(bigint,text,text) to service_role;
revoke all on function public.scriptorium_resolve_ending(bigint) from public,anon,authenticated;
grant execute on function public.scriptorium_resolve_ending(bigint) to service_role;
