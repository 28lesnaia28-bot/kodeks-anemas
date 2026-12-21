-- Investigation systems: deduction board, Caesar ciphers, NPC interrogations, factions and seals.
alter table public.cipher_puzzles add column if not exists answer_hash text;
alter table public.cipher_puzzles add column if not exists title text;
alter table public.cipher_puzzles add column if not exists reward_clue_id text;

alter table public.clue_links add column if not exists reward_clue_id text;

insert into public.clue_links (clue_a_id, clue_b_id, result_text, unlocks_branch, reward_clue_id) values
('SEAL','WITNESS','Печать и свидетель сходятся: человек с императорским перстнем прошёл к малому храму. Открыта ветка Золотых ворот.','gate',null),
('GLOVE','WAX','Мягкий воск и тяжёлая перчатка указывают на человека, который работал в скриптории перед рассветом.','soranzo',null),
('CIPHER','WITNESS','Записка и показания сторожа подтверждают маршрут к Золотым воротам.','gate',null),
('FAKE','SEAL','Подделка была отвлекающим манёвром: печать ведёт к дворцовой канцелярии.','khartsmen',null)
on conflict (clue_a_id,clue_b_id) do update set
  result_text=excluded.result_text, unlocks_branch=excluded.unlocks_branch, reward_clue_id=excluded.reward_clue_id;

insert into public.cipher_puzzles (id,title,ciphertext,alphabet,shift,answer_hash,clue_reward,active) values
('caesar_01','Путь к воротам','DG SRUWDP DXUHDP','LATIN',3,'5f4c1b313158db8bab92b3603a16f929140b968dc5dfa210f47990605436d079','CIPHER',true),
('caesar_02','До рассвета','DQWH DXURUDP','LATIN',3,'2e9b4a7a58157f5a389a6c219d5eafb38ec56064b952967c2685fd00b7485ba7','CIPHER',true),
('caesar_03','Имя рукописи','FRGHA DQHPDV','LATIN',3,'7b6fa62f08a42f4016ee9b5a64689a5be484656a0a6680a117633bf263d78b2a','CIPHER',true)
on conflict (id) do update set title=excluded.title,ciphertext=excluded.ciphertext,
  alphabet=excluded.alphabet,shift=excluded.shift,answer_hash=excluded.answer_hash,
  clue_reward=excluded.clue_reward,active=true;

insert into public.npc_profiles (id,hidden_type,correct_tone,reward_clue,false_clue,reward_text,failure_text) values
('khartsmen','fearful','pressure','SEAL','FAKE','Хартсмен вздрагивает и выдаёт спрятанную печать с императорским вензелем.','Хартсмен замыкается и повторяет, что ничего не видел.'),
('grigory','religious','scripture','FAKE','WAX','Григорий, услышав знакомые слова Писания, признаёт, что под алтарём лежит поддельный список.','Монах отворачивается: разговор о политике он считает искушением.'),
('soranzo','greedy','bribe','CIPHER','GLOVE','Соранцо принимает плату и показывает обрывок зашифрованной записки.','Купец усмехается и требует более весомого предложения.')
on conflict (id) do update set hidden_type=excluded.hidden_type,correct_tone=excluded.correct_tone,
  reward_clue=excluded.reward_clue,false_clue=excluded.false_clue,
  reward_text=excluded.reward_text,failure_text=excluded.failure_text;

create or replace function public.scriptorium_link_clues(p_user_id bigint,p_clue_a text,p_clue_b text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare a text; b text; clue_a_label text; clue_b_label text; pair record; pair_found boolean := false;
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
  values(p_user_id,'anemas','{"candle":100,"completed_links":[],"branchesDone":{}}') on conflict(user_id,book_id) do nothing;
  select state into game_state from public.player_game_state where user_id=p_user_id and book_id='anemas' for update;
  links := coalesce(game_state->'completed_links','[]'::jsonb);
  if links @> jsonb_build_array(a||'+'||b) then
    return jsonb_build_object('ok',true,'already_done',true,'message','Эта связь уже занесена в архив.');
  end if;

  if not pair_found then
    spend_result := public.scriptorium_spend_candle(p_user_id,2,'wrong_deduction');
    if not coalesce((spend_result->>'ok')::boolean,false) then
      return jsonb_build_object('ok',false,'message','Связь не сходится. Свеча уже погасла.');
    end if;
    return jsonb_build_object('ok',false,'wrong',true,'candle',spend_result->'candle','message','Связь не сходится. Нить распалась.');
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

create or replace function public.scriptorium_solve_cipher(p_user_id bigint,p_puzzle_id text,p_answer_hash text,p_shift integer)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare puzzle record; inserted integer; label text; current_state jsonb; spend_result jsonb;
begin
  select * into puzzle from public.cipher_puzzles where id=p_puzzle_id and active=true;
  if puzzle.id is null then raise exception 'puzzle_not_found'; end if;
  if p_shift<>puzzle.shift or p_answer_hash<>puzzle.answer_hash then
    spend_result := public.scriptorium_spend_candle(p_user_id,5,'wrong_cipher');
    return jsonb_build_object('ok',false,'correct',false,'candle',spend_result->'candle','message','Шифр не поддался. Свеча стала короче.');
  end if;
  insert into public.cipher_completions(user_id,puzzle_id) values(p_user_id,p_puzzle_id)
  on conflict(user_id,puzzle_id) do nothing;
  if not found then return jsonb_build_object('ok',true,'already_done',true,'message','Этот шифр уже раскрыт.'); end if;
  label := case puzzle.clue_reward
    when 'WAX' then 'Воск на изломе и надрезанное звено цепи'
    when 'SEAL' then 'Печать с императорским вензелем'
    when 'FAKE' then 'Подделка: слишком свежий пергамент'
    when 'GLOVE' then 'След тяжёлой перчатки'
    when 'CIPHER' then 'Записка с шифром на латыни и греческом'
    when 'WITNESS' then 'Слова сторожа у Золотых ворот' else null end;
  if label is not null then
    update public.player_progress set clues=case when coalesce(clues,'[]'::jsonb) @> jsonb_build_array(label)
      then coalesce(clues,'[]'::jsonb) else coalesce(clues,'[]'::jsonb)||jsonb_build_array(label) end,
      updated_at=now()
      where user_id=p_user_id and book_id='anemas';
  end if;
  insert into public.reward_ledger(user_id,source,source_id,reward)
    values(p_user_id,'cipher',p_puzzle_id,jsonb_build_object('clue',puzzle.clue_reward))
    on conflict(user_id,source,source_id) do nothing;
  return jsonb_build_object('ok',true,'correct',true,'message','Шифр раскрыт. В архив добавлена новая улика.','clue_id',puzzle.clue_reward);
end $$;

create or replace function public.scriptorium_interrogate(p_user_id bigint,p_npc_id text,p_tone text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare npc record; inserted integer; is_right boolean; label text; game_state jsonb;
begin
  if p_tone not in ('pressure','bribe','scripture') then raise exception 'invalid_tone'; end if;
  select * into npc from public.npc_profiles where id=p_npc_id;
  if npc.id is null then raise exception 'npc_not_found'; end if;
  insert into public.npc_interrogations(user_id,npc_id,tone,outcome)
    values(p_user_id,p_npc_id,p_tone,case when p_tone=npc.correct_tone then 'truth' else 'lie' end)
    on conflict(user_id,npc_id) do nothing;
  if not found then return jsonb_build_object('ok',true,'already_done',true,'message','Ты уже провёл этот допрос.'); end if;
  is_right := p_tone=npc.correct_tone;
  label := case when is_right then npc.reward_clue else npc.false_clue end;
  label := case label
    when 'WAX' then 'Воск на изломе и надрезанное звено цепи'
    when 'SEAL' then 'Печать с императорским вензелем'
    when 'FAKE' then 'Подделка: слишком свежий пергамент'
    when 'GLOVE' then 'След тяжёлой перчатки'
    when 'CIPHER' then 'Записка с шифром на латыни и греческом'
    when 'WITNESS' then 'Слова сторожа у Золотых ворот' else null end;
  if label is not null then
    update public.player_progress set clues=case when coalesce(clues,'[]'::jsonb) @> jsonb_build_array(label)
      then coalesce(clues,'[]'::jsonb) else coalesce(clues,'[]'::jsonb)||jsonb_build_array(label) end,
      updated_at=now()
      where user_id=p_user_id and book_id='anemas';
  end if;
  insert into public.player_game_state(user_id,book_id,state)
    values(p_user_id,'anemas','{"candle":100,"trust":{}}') on conflict(user_id,book_id) do nothing;
  select state into game_state from public.player_game_state where user_id=p_user_id and book_id='anemas' for update;
  if not is_right then
    game_state := jsonb_set(game_state,'{suspicion}',to_jsonb(least(100,coalesce((game_state->>'suspicion')::integer,0)+5)),true);
  end if;
  update public.player_game_state set state=game_state,updated_at=now() where user_id=p_user_id and book_id='anemas';
  return jsonb_build_object('ok',true,'correct',is_right,'lie',(not is_right and eye_level>0),
    'message',case when is_right then npc.reward_text else npc.failure_text end,
    'clue_id',case when is_right then npc.reward_clue else npc.false_clue end);
end $$;

create or replace function public.scriptorium_update_faction(p_user_id bigint,p_faction text,p_delta integer)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare game_state jsonb; trust_value integer;
begin
  if p_faction not in ('palaiologos','church','conspirators') or p_delta < -20 or p_delta > 20 then
    raise exception 'invalid_faction_change';
  end if;
  insert into public.player_game_state(user_id,book_id,state)
    values(p_user_id,'anemas','{"candle":100,"trust":{}}') on conflict(user_id,book_id) do nothing;
  select state into game_state from public.player_game_state where user_id=p_user_id and book_id='anemas' for update;
  trust_value := greatest(-100,least(100,coalesce((game_state->'trust'->>p_faction)::integer,0)+p_delta));
  game_state := jsonb_set(game_state,array['trust',p_faction],to_jsonb(trust_value),true);
  update public.player_game_state set state=game_state,updated_at=now() where user_id=p_user_id and book_id='anemas';
  return jsonb_build_object('ok',true,'faction',p_faction,'trust',trust_value);
end $$;

revoke all on function public.scriptorium_link_clues(bigint,text,text) from public,anon,authenticated;
revoke all on function public.scriptorium_solve_cipher(bigint,text,text,integer) from public,anon,authenticated;
revoke all on function public.scriptorium_interrogate(bigint,text,text) from public,anon,authenticated;
revoke all on function public.scriptorium_update_faction(bigint,text,integer) from public,anon,authenticated;
grant execute on function public.scriptorium_link_clues(bigint,text,text) to service_role;
grant execute on function public.scriptorium_solve_cipher(bigint,text,text,integer) to service_role;
grant execute on function public.scriptorium_interrogate(bigint,text,text) to service_role;
grant execute on function public.scriptorium_update_faction(bigint,text,integer) to service_role;


-- Chronograph: reduce action candle costs by 30% when owned.
create or replace function public.scriptorium_spend_candle(p_user_id bigint,p_amount integer,p_reason text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare current_state jsonb; current_candle integer; actual_cost integer; chronograph_level integer;
begin
  if p_amount<1 or p_amount>10 then raise exception 'invalid_amount'; end if;
  insert into public.player_game_state(user_id,book_id,state)
    values(p_user_id,'anemas','{"candle":100,"seals":{}}') on conflict(user_id,book_id) do nothing;
  select state into current_state from public.player_game_state
    where user_id=p_user_id and book_id='anemas' for update;
  chronograph_level := coalesce((current_state->'seals'->>'chronograph')::integer,0);
  actual_cost := case when chronograph_level>0 then greatest(1,round(p_amount*0.7)::integer) else p_amount end;
  current_candle := greatest(0,least(100,coalesce((current_state->>'candle')::integer,100)));
  if current_candle<actual_cost then
    return jsonb_build_object('ok',false,'candle',current_candle,'cost',actual_cost);
  end if;
  current_candle := current_candle-actual_cost;
  current_state := jsonb_set(current_state,'{candle}',to_jsonb(current_candle),true);
  if current_candle=0 and coalesce((current_state->>'dark_clues')::boolean,false)=false then
    current_state := jsonb_set(current_state,'{suspicion}',to_jsonb(least(100,coalesce((current_state->>'suspicion')::integer,0)+10)),true);
  end if;
  current_state := jsonb_set(current_state,'{dark_clues}',to_jsonb(current_candle=0),true);
  current_state := jsonb_set(current_state,'{last_candle_reason}',to_jsonb(left(coalesce(p_reason,'action'),40)),true);
  update public.player_game_state set state=current_state,updated_at=now()
    where user_id=p_user_id and book_id='anemas';
  return jsonb_build_object('ok',true,'candle',current_candle,'dark_clues',current_candle=0,
    'suspicion',coalesce((current_state->>'suspicion')::integer,0),'cost',actual_cost);
end $$;

-- Trust is changed by the outcome of an NPC interrogation, not by arbitrary client edits.
create or replace function public.scriptorium_interrogate(p_user_id bigint,p_npc_id text,p_tone text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare npc record; is_right boolean; label text; game_state jsonb; faction_name text; delta integer; trust_value integer; eye_level integer;
begin
  if p_tone not in ('pressure','bribe','scripture') then raise exception 'invalid_tone'; end if;
  select * into npc from public.npc_profiles where id=p_npc_id;
  if npc.id is null then raise exception 'npc_not_found'; end if;
  insert into public.npc_interrogations(user_id,npc_id,tone,outcome)
    values(p_user_id,p_npc_id,p_tone,case when p_tone=npc.correct_tone then 'truth' else 'lie' end)
    on conflict(user_id,npc_id) do nothing;
  if not found then return jsonb_build_object('ok',true,'already_done',true,'message','Ты уже провёл этот допрос.'); end if;
  is_right := p_tone=npc.correct_tone;
  label := case when is_right then npc.reward_clue else npc.false_clue end;
  label := case label
    when 'WAX' then 'Воск на изломе и надрезанное звено цепи'
    when 'SEAL' then 'Печать с императорским вензелем'
    when 'FAKE' then 'Подделка: слишком свежий пергамент'
    when 'GLOVE' then 'След тяжёлой перчатки'
    when 'CIPHER' then 'Записка с шифром на латыни и греческом'
    when 'WITNESS' then 'Слова сторожа у Золотых ворот' else null end;
  if label is not null then
    update public.player_progress set clues=case when coalesce(clues,'[]'::jsonb) @> jsonb_build_array(label)
      then coalesce(clues,'[]'::jsonb) else coalesce(clues,'[]'::jsonb)||jsonb_build_array(label) end,
      updated_at=now()
      where user_id=p_user_id and book_id='anemas';
  end if;
  insert into public.player_game_state(user_id,book_id,state)
    values(p_user_id,'anemas','{"candle":100,"trust":{}}') on conflict(user_id,book_id) do nothing;
  select state into game_state from public.player_game_state where user_id=p_user_id and book_id='anemas' for update;
  eye_level := coalesce((game_state->'seals'->>'scribe_eye')::integer,0);
  faction_name := case p_npc_id when 'khartsmen' then 'palaiologos' when 'grigory' then 'church' else 'conspirators' end;
  delta := case when is_right then 5 else -3 end;
  game_state := jsonb_set(game_state,'{trust}',coalesce(game_state->'trust','{}'::jsonb),true);
  trust_value := greatest(-100,least(100,coalesce((game_state->'trust'->>faction_name)::integer,0)+delta));
  game_state := jsonb_set(game_state,array['trust',faction_name],to_jsonb(trust_value),true);
  if not is_right then
    game_state := jsonb_set(game_state,'{suspicion}',to_jsonb(least(100,coalesce((game_state->>'suspicion')::integer,0)+5)),true);
  end if;
  update public.player_game_state set state=game_state,updated_at=now() where user_id=p_user_id and book_id='anemas';
  return jsonb_build_object('ok',true,'correct',is_right,'lie',not is_right,
    'message',case when is_right then npc.reward_text else npc.failure_text end,
    'clue_id',case when is_right then npc.reward_clue else npc.false_clue end,
    'faction',faction_name,'trust',trust_value,'suspicion',coalesce((game_state->>'suspicion')::integer,0));
end $$;

create or replace function public.scriptorium_use_truth_ink(p_user_id bigint)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare game_state jsonb; seal_level integer;
begin
  insert into public.player_game_state(user_id,book_id,state)
    values(p_user_id,'anemas','{"candle":100,"seals":{}}') on conflict(user_id,book_id) do nothing;
  select state into game_state from public.player_game_state
    where user_id=p_user_id and book_id='anemas' for update;
  seal_level := coalesce((game_state->'seals'->>'truth_ink')::integer,0);
  if seal_level<1 then return jsonb_build_object('ok',false,'message','Чернил Правды нет в реликварии.'); end if;
  if coalesce((game_state->>'truth_ink_used')::boolean,false) then
    return jsonb_build_object('ok',false,'message','Чернила Правды уже использованы в этой главе.');
  end if;
  game_state := jsonb_set(game_state,'{truth_ink_used}','true'::jsonb,true);
  update public.player_game_state set state=game_state,updated_at=now()
    where user_id=p_user_id and book_id='anemas';
  return jsonb_build_object('ok',true,'message','Чернила Правды отменили фатальный выбор.');
end $$;

revoke all on function public.scriptorium_use_truth_ink(bigint) from public,anon,authenticated;
grant execute on function public.scriptorium_use_truth_ink(bigint) to service_role;


-- Re-declare referral reward routine so it also works for existing game-state rows
-- where the seals object has not been initialized yet.
create or replace function public.scriptorium_qualify_referral(p_invitee_id bigint)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare referrer bigint; seal_name text; inviter_state jsonb; invitee_state jsonb; seal_level integer;
begin
  update public.referrals set status='qualified',qualified_at=now()
    where invitee_id=p_invitee_id and status='started'
    returning referrer_id into referrer;
  if referrer is null then return jsonb_build_object('ok',true,'already_qualified',true); end if;

  seal_name := (array['scribe_eye','truth_ink','chronograph'])[1+floor(random()*3)::integer];

  insert into public.player_game_state(user_id,book_id,state)
    values(referrer,'anemas','{"candle":100,"wax":0,"seals":{}}') on conflict(user_id,book_id) do nothing;
  select state into inviter_state from public.player_game_state
    where user_id=referrer and book_id='anemas' for update;
  inviter_state := jsonb_set(inviter_state,'{wax}',to_jsonb(coalesce((inviter_state->>'wax')::integer,0)+1),true);
  inviter_state := jsonb_set(inviter_state,'{seals}',coalesce(inviter_state->'seals','{}'::jsonb),true);
  seal_level := least(3,coalesce((inviter_state->'seals'->>seal_name)::integer,0)+1);
  inviter_state := jsonb_set(inviter_state,array['seals',seal_name],to_jsonb(seal_level),true);
  update public.player_game_state set state=inviter_state,updated_at=now()
    where user_id=referrer and book_id='anemas';

  insert into public.player_game_state(user_id,book_id,state)
    values(p_invitee_id,'anemas','{"candle":100,"wax":0,"seals":{}}') on conflict(user_id,book_id) do nothing;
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
  return jsonb_build_object('ok',true,'rewarded',true,'seal',seal_name,'seal_level',seal_level);
end $$;


create table if not exists public.faction_events (
  user_id bigint not null,
  choice_id text not null,
  faction_id text not null,
  delta integer not null,
  created_at timestamptz not null default now(),
  primary key(user_id,choice_id)
);
alter table public.faction_events enable row level security;

create or replace function public.scriptorium_apply_faction_choice(p_user_id bigint,p_choice_id text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare faction_name text; trust_delta integer; game_state jsonb; trust_value integer;
begin
  faction_name := case p_choice_id
    when 'khartsmen_pressure' then 'palaiologos'
    when 'grigory_trust' then 'church'
    when 'soranzo_trust' then 'conspirators'
    else null end;
  if faction_name is null then raise exception 'unknown_choice'; end if;
  trust_delta := 5;
  insert into public.faction_events(user_id,choice_id,faction_id,delta)
    values(p_user_id,p_choice_id,faction_name,trust_delta)
    on conflict(user_id,choice_id) do nothing;
  if not found then return jsonb_build_object('ok',true,'already_applied',true); end if;
  insert into public.player_game_state(user_id,book_id,state)
    values(p_user_id,'anemas','{"candle":100,"trust":{}}') on conflict(user_id,book_id) do nothing;
  select state into game_state from public.player_game_state
    where user_id=p_user_id and book_id='anemas' for update;
  game_state := jsonb_set(game_state,'{trust}',coalesce(game_state->'trust','{}'::jsonb),true);
  trust_value := greatest(-100,least(100,coalesce((game_state->'trust'->>faction_name)::integer,0)+trust_delta));
  game_state := jsonb_set(game_state,array['trust',faction_name],to_jsonb(trust_value),true);
  update public.player_game_state set state=game_state,updated_at=now()
    where user_id=p_user_id and book_id='anemas';
  return jsonb_build_object('ok',true,'faction',faction_name,'trust',trust_value);
end $$;

revoke all on function public.scriptorium_apply_faction_choice(bigint,text) from public,anon,authenticated;
grant execute on function public.scriptorium_apply_faction_choice(bigint,text) to service_role;


create or replace function public.scriptorium_resolve_ending(p_user_id bigint)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare game_state jsonb; progress_row record; emperor integer; church_trust integer; conspiracy integer;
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
    if suspicion>=60 or (candle=0 and emperor<0 and church_trust<0) then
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

revoke all on function public.scriptorium_resolve_ending(bigint) from public,anon,authenticated;
grant execute on function public.scriptorium_resolve_ending(bigint) to service_role;


create or replace function public.scriptorium_reset_book(p_user_id bigint)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare current_state jsonb; new_state jsonb;
begin
  insert into public.player_game_state(user_id,book_id,state)
    values(p_user_id,'anemas','{"candle":100,"seals":{},"trust":{}}') on conflict(user_id,book_id) do nothing;
  select state into current_state from public.player_game_state
    where user_id=p_user_id and book_id='anemas' for update;
  new_state := jsonb_build_object(
    'candle',100,'dark_clues',false,'suspicion',0,
    'trust',jsonb_build_object('palaiologos',0,'church',0,'conspirators',0),
    'seals',coalesce(current_state->'seals','{}'::jsonb),
    'wax',coalesce(current_state->'wax','0'::jsonb),
    'truth_ink_used',false,'completed_links','[]'::jsonb,'branchesDone','{}'::jsonb
  );
  delete from public.cipher_completions where user_id=p_user_id;
  delete from public.npc_interrogations where user_id=p_user_id;
  delete from public.faction_events where user_id=p_user_id;
  update public.player_game_state set state=new_state,updated_at=now()
    where user_id=p_user_id and book_id='anemas';
  return jsonb_build_object('ok',true,'state',new_state);
end $$;

revoke all on function public.scriptorium_reset_book(bigint) from public,anon,authenticated;
grant execute on function public.scriptorium_reset_book(bigint) to service_role;


-- Explicit server-only access to the faction idempotency ledger.
revoke all on table public.faction_events from anon, authenticated;
grant select, insert, update, delete on table public.faction_events to service_role;
