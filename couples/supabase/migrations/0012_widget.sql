-- Виджет на iPhone (через приложение Scriptable).
-- У каждого пользователя свой секретный ключ виджета; по нему функция widget_data
-- отдаёт только то, что показывает виджет: котика и его настроение, дни вместе,
-- ближайшую дату и настроение партнёра. Ключ можно сбросить в настройках.

create table if not exists public.widget_tokens (
  user_id     uuid primary key references auth.users (id) on delete cascade,
  token       text not null unique default replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''),
  created_at  timestamptz not null default now()
);

-- Прямого доступа к таблице нет ни у кого: только через функции ниже.
alter table public.widget_tokens enable row level security;

create or replace function public.my_widget_token()
returns text
language plpgsql
security definer set search_path = public
as $$
declare
  t text;
begin
  if auth.uid() is null then
    raise exception 'not signed in';
  end if;
  insert into widget_tokens (user_id) values (auth.uid()) on conflict (user_id) do nothing;
  select token into t from widget_tokens where user_id = auth.uid();
  return t;
end;
$$;

create or replace function public.reset_widget_token()
returns text
language plpgsql
security definer set search_path = public
as $$
declare
  t text;
begin
  if auth.uid() is null then
    raise exception 'not signed in';
  end if;
  delete from widget_tokens where user_id = auth.uid();
  insert into widget_tokens (user_id) values (auth.uid()) returning token into t;
  return t;
end;
$$;

-- Данные для виджета. Настроение питомца считается так же, как в приложении:
-- задания дня (настроения обоих, вопрос дня от обоих, переписка) по часовому поясу пары.
create or replace function public.widget_data(p_token text)
returns json
language plpgsql
stable
security definer set search_path = public
as $$
declare
  uid        uuid;
  me         profiles;
  partner    profiles;
  c          couples;
  tz         text;
  now_local  timestamp;
  d          date;
  day_start  timestamptz;
  qid        int;
  qcount     int;
  score      int := 0;
  mood       text;
  ev_title   text;
  ev_emoji   text;
  ev_date    date;
begin
  if p_token is null or length(p_token) < 32 then
    return json_build_object('error', 'bad_token');
  end if;
  select user_id into uid from widget_tokens where token = p_token;
  if uid is null then
    return json_build_object('error', 'bad_token');
  end if;

  select * into me from profiles where id = uid;
  if me.couple_id is null then
    return json_build_object('error', 'no_couple');
  end if;
  select * into c from couples where id = me.couple_id;
  select * into partner from profiles where couple_id = c.id and id <> uid limit 1;

  tz := coalesce(c.timezone, 'Asia/Almaty');
  now_local := now() at time zone tz;
  d := now_local::date;
  day_start := d::timestamp at time zone tz;

  -- задания дня
  if me.mood_updated_at >= day_start then score := score + 1; end if;
  if partner.mood_updated_at >= day_start then score := score + 1; end if;
  select count(*) into qcount from questions;
  if qcount > 0 then
    select id into qid from questions order by id offset ((d - date '2024-01-01') % qcount) limit 1;
    if exists (select 1 from answers where question_id = qid and user_id = uid) then score := score + 1; end if;
    if partner.id is not null and exists (select 1 from answers where question_id = qid and user_id = partner.id) then
      score := score + 1;
    end if;
  end if;
  if exists (select 1 from messages where couple_id = c.id and created_at >= day_start) then score := score + 1; end if;

  mood := case
    when extract(hour from now_local) < 7 and score < 5 then 'sleepy'
    when score >= 4 then 'happy'
    when score >= 1 then 'ok'
    else 'sad'
  end;

  -- ближайшая важная дата (ежегодные — в этом или следующем году)
  select e.title, e.emoji, e.next_date into ev_title, ev_emoji, ev_date
  from (
    select title, emoji,
      case
        when not repeats_yearly then date
        when (date + make_interval(years => (extract(year from d) - extract(year from date))::int))::date >= d
          then (date + make_interval(years => (extract(year from d) - extract(year from date))::int))::date
        else (date + make_interval(years => (extract(year from d) - extract(year from date))::int + 1))::date
      end as next_date
    from events
    where couple_id = c.id
  ) e
  where e.next_date >= d
  order by e.next_date
  limit 1;

  return json_build_object(
    'petName', c.pet_name,
    'petKind', c.pet_kind,
    'petMood', mood,
    'score', score,
    'daysTogether', case when c.started_on is null then null else d - c.started_on end,
    'me', json_build_object('mood', me.mood),
    'partner', case when partner.id is null then null else json_build_object(
      'name', coalesce(nullif(trim(me.partner_nickname), ''), nullif(trim(partner.display_name), ''), 'Партнёр'),
      'mood', partner.mood,
      'note', partner.mood_note,
      'moodAt', partner.mood_updated_at,
      'lastSeen', partner.last_seen_at
    ) end,
    'nextEvent', case when ev_title is null then null else json_build_object('title', ev_title, 'emoji', ev_emoji, 'days', ev_date - d) end,
    'updatedAt', now()
  );
end;
$$;

revoke all on function public.my_widget_token() from public, anon;
revoke all on function public.reset_widget_token() from public, anon;
grant execute on function public.my_widget_token() to authenticated;
grant execute on function public.reset_widget_token() to authenticated;
-- виджет ходит без входа в аккаунт, с одним только ключом
grant execute on function public.widget_data(text) to anon, authenticated;
