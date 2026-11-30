-- Remedy: полная настройка базы для нового проекта (0001–0012). Вставьте целиком в SQL Editor и нажмите Run.
-- После развёртывания функций notify и reminders выполните ещё 0008_reminders_cron.sql.

-- Remedy: приложение для пар
-- Схема базы данных Supabase (Postgres) с Row Level Security.
-- Применить: Supabase Dashboard → SQL Editor → вставить файл → Run
-- или `supabase db push` при использовании Supabase CLI.

-- ---------------------------------------------------------------------------
-- Пары и профили
-- ---------------------------------------------------------------------------

create table public.couples (
  id           uuid primary key default gen_random_uuid(),
  invite_code  text not null unique,
  started_on   date,                -- дата начала отношений
  created_by   uuid not null references auth.users (id) on delete cascade,
  created_at   timestamptz not null default now()
);

create table public.profiles (
  id               uuid primary key references auth.users (id) on delete cascade,
  display_name     text not null default '',
  couple_id        uuid references public.couples (id) on delete set null,
  mood             text,             -- эмодзи настроения
  mood_note        text,
  mood_updated_at  timestamptz,
  created_at       timestamptz not null default now()
);

create index profiles_couple_id_idx on public.profiles (couple_id);

-- Профиль создаётся автоматически при регистрации.
create function public.handle_new_user()
returns trigger
language plpgsql
security definer set search_path = public
as $$
begin
  insert into public.profiles (id, display_name)
  values (new.id, coalesce(new.raw_user_meta_data ->> 'display_name', ''));
  return new;
end;
$$;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- Пара текущего пользователя. security definer, чтобы не было рекурсии в RLS.
create function public.my_couple_id()
returns uuid
language sql
stable
security definer set search_path = public
as $$
  select couple_id from public.profiles where id = auth.uid();
$$;

-- Создать пару и получить код-приглашение.
create function public.create_couple()
returns public.couples
language plpgsql
security definer set search_path = public
as $$
declare
  c public.couples;
  code text;
begin
  if auth.uid() is null then
    raise exception 'not authenticated';
  end if;
  if public.my_couple_id() is not null then
    raise exception 'already in a couple';
  end if;

  loop
    code := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6));
    exit when not exists (select 1 from public.couples where invite_code = code);
  end loop;

  insert into public.couples (invite_code, created_by)
  values (code, auth.uid())
  returning * into c;

  update public.profiles set couple_id = c.id where id = auth.uid();
  return c;
end;
$$;

-- Присоединиться к паре по коду.
create function public.join_couple(code text)
returns public.couples
language plpgsql
security definer set search_path = public
as $$
declare
  c public.couples;
  members int;
begin
  if auth.uid() is null then
    raise exception 'not authenticated';
  end if;
  if public.my_couple_id() is not null then
    raise exception 'already in a couple';
  end if;

  select * into c from public.couples where invite_code = upper(trim(code));
  if c.id is null then
    raise exception 'invalid code';
  end if;

  select count(*) into members from public.profiles where couple_id = c.id;
  if members >= 2 then
    raise exception 'couple is full';
  end if;

  update public.profiles set couple_id = c.id where id = auth.uid();
  return c;
end;
$$;

-- Выйти из пары (данные пары остаются у партнёра).
create function public.leave_couple()
returns void
language sql
security definer set search_path = public
as $$
  update public.profiles set couple_id = null where id = auth.uid();
$$;

alter table public.couples enable row level security;
alter table public.profiles enable row level security;

create policy "couple: members read"
  on public.couples for select
  using (id = public.my_couple_id());

create policy "couple: members update"
  on public.couples for update
  using (id = public.my_couple_id())
  with check (id = public.my_couple_id());

create policy "profiles: read self and partner"
  on public.profiles for select
  using (id = auth.uid() or couple_id = public.my_couple_id());

-- couple_id меняется только через RPC (create/join/leave).
create policy "profiles: update self"
  on public.profiles for update
  using (id = auth.uid())
  with check (id = auth.uid() and couple_id is not distinct from public.my_couple_id());

-- ---------------------------------------------------------------------------
-- Важные даты
-- ---------------------------------------------------------------------------

create table public.events (
  id              uuid primary key default gen_random_uuid(),
  couple_id       uuid not null references public.couples (id) on delete cascade,
  title           text not null,
  date            date not null,
  emoji           text not null default '📅',
  repeats_yearly  boolean not null default false,
  note            text,
  created_by      uuid not null default auth.uid() references auth.users (id) on delete cascade,
  created_at      timestamptz not null default now()
);

create index events_couple_id_idx on public.events (couple_id);

-- ---------------------------------------------------------------------------
-- Вопросы для пары
-- ---------------------------------------------------------------------------

create table public.questions (
  id        serial primary key,
  category  text not null,
  text      text not null
);

create table public.answers (
  id           uuid primary key default gen_random_uuid(),
  couple_id    uuid not null references public.couples (id) on delete cascade,
  question_id  int not null references public.questions (id) on delete cascade,
  user_id      uuid not null default auth.uid() references auth.users (id) on delete cascade,
  body         text not null,
  created_at   timestamptz not null default now(),
  unique (user_id, question_id)
);

create index answers_couple_question_idx on public.answers (couple_id, question_id);

-- Проверка, ответил ли текущий пользователь на вопрос (для RLS, без рекурсии).
create function public.i_answered(q int)
returns boolean
language sql
stable
security definer set search_path = public
as $$
  select exists (select 1 from public.answers where question_id = q and user_id = auth.uid());
$$;

-- Ответил ли партнёр на вопрос (сам ответ при этом остаётся скрыт).
create function public.partner_answered(q int)
returns boolean
language sql
stable
security definer set search_path = public
as $$
  select exists (
    select 1 from public.answers
    where question_id = q
      and couple_id = public.my_couple_id()
      and user_id <> auth.uid()
  );
$$;

-- ---------------------------------------------------------------------------
-- Общие списки и желания
-- ---------------------------------------------------------------------------

create table public.lists (
  id          uuid primary key default gen_random_uuid(),
  couple_id   uuid not null references public.couples (id) on delete cascade,
  title       text not null,
  emoji       text not null default '📝',
  created_by  uuid not null default auth.uid() references auth.users (id) on delete cascade,
  created_at  timestamptz not null default now()
);

create table public.list_items (
  id          uuid primary key default gen_random_uuid(),
  list_id     uuid not null references public.lists (id) on delete cascade,
  couple_id   uuid not null references public.couples (id) on delete cascade,
  text        text not null,
  done        boolean not null default false,
  created_by  uuid not null default auth.uid() references auth.users (id) on delete cascade,
  created_at  timestamptz not null default now()
);

create index lists_couple_id_idx on public.lists (couple_id);
create index list_items_list_id_idx on public.list_items (list_id);

-- ---------------------------------------------------------------------------
-- Чат
-- ---------------------------------------------------------------------------

create table public.messages (
  id          uuid primary key default gen_random_uuid(),
  couple_id   uuid not null references public.couples (id) on delete cascade,
  sender_id   uuid not null default auth.uid() references auth.users (id) on delete cascade,
  body        text not null,
  kind        text not null default 'text' check (kind in ('text', 'thinking')),
  created_at  timestamptz not null default now()
);

create index messages_couple_created_idx on public.messages (couple_id, created_at desc);

-- ---------------------------------------------------------------------------
-- RLS для данных пары
-- ---------------------------------------------------------------------------

alter table public.events enable row level security;
alter table public.questions enable row level security;
alter table public.answers enable row level security;
alter table public.lists enable row level security;
alter table public.list_items enable row level security;
alter table public.messages enable row level security;

create policy "events: couple all"
  on public.events for all
  using (couple_id = public.my_couple_id())
  with check (couple_id = public.my_couple_id());

create policy "questions: authenticated read"
  on public.questions for select
  to authenticated
  using (true);

-- Ответ партнёра виден только после того, как ответил сам.
create policy "answers: read own, partner after answering"
  on public.answers for select
  using (
    user_id = auth.uid()
    or (couple_id = public.my_couple_id() and public.i_answered(question_id))
  );

create policy "answers: insert own"
  on public.answers for insert
  with check (user_id = auth.uid() and couple_id = public.my_couple_id());

create policy "answers: update own"
  on public.answers for update
  using (user_id = auth.uid())
  with check (user_id = auth.uid() and couple_id = public.my_couple_id());

create policy "lists: couple all"
  on public.lists for all
  using (couple_id = public.my_couple_id())
  with check (couple_id = public.my_couple_id());

create policy "list_items: couple all"
  on public.list_items for all
  using (couple_id = public.my_couple_id())
  with check (
    couple_id = public.my_couple_id()
    and exists (select 1 from public.lists l where l.id = list_id and l.couple_id = public.my_couple_id())
  );

create policy "messages: couple read"
  on public.messages for select
  using (couple_id = public.my_couple_id());

create policy "messages: send own"
  on public.messages for insert
  with check (sender_id = auth.uid() and couple_id = public.my_couple_id());

-- ---------------------------------------------------------------------------
-- Realtime
-- ---------------------------------------------------------------------------

alter publication supabase_realtime add table public.messages;
alter publication supabase_realtime add table public.profiles;
alter publication supabase_realtime add table public.list_items;
alter publication supabase_realtime add table public.answers;
alter publication supabase_realtime add table public.events;
alter publication supabase_realtime add table public.couples;

-- ---------------------------------------------------------------------------
-- Стартовый набор вопросов
-- ---------------------------------------------------------------------------

insert into public.questions (category, text) values
  ('Знакомство', 'Что ты подумал(а) обо мне при первой встрече?'),
  ('Знакомство', 'Какой момент наших отношений ты вспоминаешь чаще всего?'),
  ('Знакомство', 'Когда ты понял(а), что я тебе по-настоящему нравлюсь?'),
  ('Глубокие', 'Что для тебя значит чувствовать себя любимым(ой)?'),
  ('Глубокие', 'Чего ты боишься больше всего в отношениях?'),
  ('Глубокие', 'За что ты благодарен(на) мне на этой неделе?'),
  ('Глубокие', 'Какая моя привычка тебя больше всего умиляет?'),
  ('Глубокие', 'Есть ли что-то, о чём тебе сложно со мной говорить?'),
  ('Глубокие', 'Как мне лучше поддержать тебя, когда тебе плохо?'),
  ('Будущее', 'Где ты видишь нас через пять лет?'),
  ('Будущее', 'Какое путешествие ты хочешь совершить вместе?'),
  ('Будущее', 'Какую традицию ты хотел(а) бы завести вместе?'),
  ('Будущее', 'Каким был бы наш идеальный выходной через 10 лет?'),
  ('Будущее', 'Чему новому ты хочешь научиться вместе со мной?'),
  ('Весёлые', 'Если бы мы были героями фильма, какой это был бы жанр?'),
  ('Весёлые', 'Какую суперсилу ты бы мне дал(а)?'),
  ('Весёлые', 'Какое блюдо описывает наши отношения?'),
  ('Весёлые', 'Какая песня — «наша»?'),
  ('Весёлые', 'Что бы ты сделал(а), если бы мы поменялись телами на день?'),
  ('Весёлые', 'Какое самое странное свидание ты хочешь устроить?'),
  ('Близость', 'Какой мой жест заботы тебе особенно приятен?'),
  ('Близость', 'Когда ты чувствуешь себя ближе всего ко мне?'),
  ('Близость', 'Какой комплимент от меня ты запомнил(а) надолго?'),
  ('Близость', 'Что тебе хочется чаще делать вместе?'),
  ('Ценности', 'Что для тебя самое важное в семье?'),
  ('Ценности', 'Как ты хочешь, чтобы мы решали ссоры?'),
  ('Ценности', 'Какой совет ты дал(а) бы паре, которая только начала встречаться?'),
  ('Ценности', 'Что ты хотел(а) бы, чтобы я знал(а) о тебе лучше?'),
  ('Ценности', 'Какое наше общее достижение ты ценишь больше всего?'),
  ('Ценности', 'За что ты гордишься нами?');

-- Общий питомец пары.
-- Применить после 0001_init.sql: SQL Editor → вставить файл → Run.

alter table public.couples
  add column if not exists pet_name  text not null default 'Пушок',
  add column if not exists pet_kind  text not null default 'cat'
    check (pet_kind in ('cat', 'dog', 'bunny', 'bear')),
  add column if not exists pet_pats  integer not null default 0;

-- Погладить питомца: атомарно увеличивает счётчик, чтобы одновременные
-- нажатия обоих партнёров не терялись.
create or replace function public.pet_pat()
returns integer
language sql
security definer set search_path = public
as $$
  update public.couples
     set pet_pats = pet_pats + 1
   where id = public.my_couple_id()
  returning pet_pats;
$$;

-- Push-уведомления.
-- Применить после 0001–0003: SQL Editor → вставить файл → Run.
-- Также нужна Edge Function `notify` (supabase/functions/notify/index.ts) с выключенной проверкой JWT.

create extension if not exists pg_net;

-- Подписки браузеров/телефонов на уведомления (по одной на устройство).
create table if not exists public.push_subscriptions (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null default auth.uid() references auth.users (id) on delete cascade,
  endpoint    text not null unique,
  p256dh      text not null,
  auth        text not null,
  created_at  timestamptz not null default now()
);

create index if not exists push_subscriptions_user_idx on public.push_subscriptions (user_id);

alter table public.push_subscriptions enable row level security;

drop policy if exists "push: own read" on public.push_subscriptions;
drop policy if exists "push: own insert" on public.push_subscriptions;
drop policy if exists "push: own update" on public.push_subscriptions;
drop policy if exists "push: own delete" on public.push_subscriptions;

create policy "push: own read" on public.push_subscriptions for select using (user_id = auth.uid());
create policy "push: own insert" on public.push_subscriptions for insert with check (user_id = auth.uid());
create policy "push: own update" on public.push_subscriptions for update using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy "push: own delete" on public.push_subscriptions for delete using (user_id = auth.uid());

-- Ключи VAPID. Функция notify создаёт их сама при первом запуске.
-- RLS без политик + отозванные права: читать может только серверная функция (service role).
create table if not exists public.push_vapid (
  id           int primary key default 1 check (id = 1),
  public_key   text not null,
  private_key  text not null,
  created_at   timestamptz not null default now()
);

alter table public.push_vapid enable row level security;
revoke all on public.push_vapid from anon, authenticated;

-- Сообщить функции notify о новом событии. Функция сама перечитывает строку из базы,
-- поэтому в запросе передаётся только имя таблицы и id — подделать текст уведомления нельзя.
create or replace function public.notify_partner()
returns trigger
language plpgsql
security definer set search_path = public
as $$
begin
  perform net.http_post(
    url := 'https://ksuamdunohzzstukmktj.supabase.co/functions/v1/notify',
    body := jsonb_build_object('table', tg_table_name, 'id', new.id),
    headers := jsonb_build_object('Content-Type', 'application/json')
  );
  return new;
exception when others then
  -- Уведомление не должно мешать сохранению сообщения, ответа или настроения.
  return new;
end;
$$;

drop trigger if exists notify_on_message on public.messages;
create trigger notify_on_message
  after insert on public.messages
  for each row execute function public.notify_partner();

drop trigger if exists notify_on_answer on public.answers;
create trigger notify_on_answer
  after insert on public.answers
  for each row execute function public.notify_partner();

drop trigger if exists notify_on_mood on public.profiles;
create trigger notify_on_mood
  after update of mood on public.profiles
  for each row
  when (new.mood is distinct from old.mood and new.mood is not null and new.couple_id is not null)
  execute function public.notify_partner();

-- Чат: реакции на сообщения и отметки о прочтении.
-- Применить после 0001–0004: SQL Editor → вставить файл → Run.

-- Реакции: { "<user_id>": "❤️" } — у каждого партнёра одна реакция на сообщение.
alter table public.messages add column if not exists reactions jsonb not null default '{}'::jsonb;

-- Поставить, сменить или снять свою реакцию. Сообщения напрямую менять нельзя (RLS разрешает
-- только вставку), поэтому реакции идут через эту функцию: она трогает только свою запись.
create or replace function public.react_message(message_id uuid, emoji text)
returns jsonb
language plpgsql
security definer set search_path = public
as $$
declare
  result jsonb;
begin
  if auth.uid() is null then
    raise exception 'not authenticated';
  end if;
  if emoji is not null and (length(emoji) = 0 or length(emoji) > 16) then
    raise exception 'bad emoji';
  end if;

  update public.messages m
     set reactions = case
       when emoji is null or m.reactions ->> auth.uid()::text = emoji then m.reactions - auth.uid()::text
       else m.reactions || jsonb_build_object(auth.uid()::text, emoji)
     end
   where m.id = message_id
     and m.couple_id = public.my_couple_id()
  returning m.reactions into result;

  if result is null then
    raise exception 'message not found';
  end if;
  return result;
end;
$$;

-- Когда каждый последний раз читал чат.
create table if not exists public.chat_reads (
  user_id       uuid primary key default auth.uid() references auth.users (id) on delete cascade,
  couple_id     uuid not null references public.couples (id) on delete cascade,
  last_read_at  timestamptz not null default now()
);

alter table public.chat_reads enable row level security;

drop policy if exists "chat_reads: couple read" on public.chat_reads;
drop policy if exists "chat_reads: own insert" on public.chat_reads;
drop policy if exists "chat_reads: own update" on public.chat_reads;

create policy "chat_reads: couple read" on public.chat_reads
  for select using (couple_id = public.my_couple_id());
create policy "chat_reads: own insert" on public.chat_reads
  for insert with check (user_id = auth.uid() and couple_id = public.my_couple_id());
create policy "chat_reads: own update" on public.chat_reads
  for update using (user_id = auth.uid()) with check (user_id = auth.uid() and couple_id = public.my_couple_id());

do $$
begin
  if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'chat_reads') then
    alter publication supabase_realtime add table public.chat_reads;
  end if;
end;
$$;

-- Фото и видео в чате + «был(а) в сети».
-- Применить после 0001–0005: SQL Editor → вставить файл → Run.

-- «Был(а) в сети»: приложение обновляет время, пока открыто, и при сворачивании.
alter table public.profiles add column if not exists last_seen_at timestamptz;

-- Сообщения с медиа: kind = 'media', файл лежит в хранилище chat-media по пути «<couple_id>/<файл>».
alter table public.messages add column if not exists media_path text;
alter table public.messages add column if not exists media_type text;
alter table public.messages add column if not exists media_width integer;
alter table public.messages add column if not exists media_height integer;

alter table public.messages drop constraint if exists messages_kind_check;
alter table public.messages add constraint messages_kind_check check (kind in ('text', 'thinking', 'media'));

alter table public.messages drop constraint if exists messages_media_check;
alter table public.messages add constraint messages_media_check check (
  (kind <> 'media' and media_path is null)
  or (kind = 'media' and media_type in ('image', 'video') and media_path like couple_id::text || '/%')
);

-- Закрытое хранилище: файл до 50 МБ, только картинки и видео.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('chat-media', 'chat-media', false, 52428800, array['image/*', 'video/*'])
on conflict (id) do update
  set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

-- Доступ к файлам — только своей паре (первая папка пути = id пары).
drop policy if exists "chat-media: couple read" on storage.objects;
drop policy if exists "chat-media: couple upload" on storage.objects;
drop policy if exists "chat-media: own delete" on storage.objects;

create policy "chat-media: couple read" on storage.objects
  for select to authenticated
  using (bucket_id = 'chat-media' and (storage.foldername(name))[1] = public.my_couple_id()::text);

create policy "chat-media: couple upload" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'chat-media' and (storage.foldername(name))[1] = public.my_couple_id()::text);

create policy "chat-media: own delete" on storage.objects
  for delete to authenticated
  using (bucket_id = 'chat-media' and owner_id = auth.uid()::text);

-- Большое обновление: рост питомца и серии дней, голосовые и ответы в чате,
-- альбом «Наши моменты», капсула времени, игра «Кто лучше знает», напоминания.
-- Применить после 0001–0006: SQL Editor → вставить файл → Run.

-- ---------------------------------------------------------------------------
-- Часовой пояс пары (для напоминаний в 9:00 и 20:00 по местному времени)
-- ---------------------------------------------------------------------------
alter table public.couples add column if not exists timezone text not null default 'Asia/Almaty';

-- ---------------------------------------------------------------------------
-- Активность по дням → серии дней и рост питомца
-- ---------------------------------------------------------------------------
create table if not exists public.activity_days (
  user_id    uuid not null default auth.uid() references auth.users (id) on delete cascade,
  couple_id  uuid not null references public.couples (id) on delete cascade,
  day        date not null,
  primary key (user_id, day)
);

create index if not exists activity_days_couple_idx on public.activity_days (couple_id, day);

alter table public.activity_days enable row level security;
drop policy if exists "activity: couple read" on public.activity_days;
drop policy if exists "activity: own insert" on public.activity_days;
create policy "activity: couple read" on public.activity_days for select using (couple_id = public.my_couple_id());
create policy "activity: own insert" on public.activity_days
  for insert with check (user_id = auth.uid() and couple_id = public.my_couple_id());

-- Статистика пары: дни, когда заходили ОБА, текущая и лучшая серия подряд.
create or replace function public.couple_stats()
returns json
language sql
stable
security definer set search_path = public
as $$
  with both_days as (
    select day
    from public.activity_days
    where couple_id = public.my_couple_id()
    group by day
    having count(distinct user_id) >= 2
  ),
  runs as (
    select day, day - (row_number() over (order by day))::int as grp from both_days
  ),
  streaks as (
    select min(day) as start_day, max(day) as end_day, count(*) as len from runs group by grp
  ),
  local_today as (
    select (now() at time zone coalesce((select timezone from public.couples where id = public.my_couple_id()), 'Asia/Almaty'))::date as d
  )
  select json_build_object(
    'days_together', (select count(*) from both_days),
    'streak', coalesce((select len from streaks, local_today where end_day >= local_today.d - 1 order by end_day desc limit 1), 0),
    'best_streak', coalesce((select max(len) from streaks), 0),
    'today_both', exists (select 1 from both_days, local_today where day = local_today.d)
  );
$$;

-- ---------------------------------------------------------------------------
-- Чат: ответы и голосовые сообщения
-- ---------------------------------------------------------------------------
alter table public.messages add column if not exists reply_to uuid references public.messages (id) on delete set null;
alter table public.messages add column if not exists media_duration numeric;

alter table public.messages drop constraint if exists messages_kind_check;
alter table public.messages add constraint messages_kind_check check (kind in ('text', 'thinking', 'media', 'voice'));

alter table public.messages drop constraint if exists messages_media_check;
alter table public.messages add constraint messages_media_check check (
  (kind not in ('media', 'voice') and media_path is null)
  or (kind = 'media' and media_type in ('image', 'video') and media_path like couple_id::text || '/%')
  or (kind = 'voice' and media_type = 'audio' and media_path like couple_id::text || '/%')
);

update storage.buckets
   set allowed_mime_types = array['image/*', 'video/*', 'audio/*']
 where id = 'chat-media';

-- ---------------------------------------------------------------------------
-- Альбом «Наши моменты»: воспоминания с фото/видео, датой и подписью
-- ---------------------------------------------------------------------------
create table if not exists public.moments (
  id           uuid primary key default gen_random_uuid(),
  couple_id    uuid not null references public.couples (id) on delete cascade,
  created_by   uuid not null default auth.uid() references auth.users (id) on delete cascade,
  title        text not null default '',
  happened_on  date not null default current_date,
  media_path   text not null,
  media_type   text not null check (media_type in ('image', 'video')),
  media_width  integer,
  media_height integer,
  created_at   timestamptz not null default now(),
  check (media_path like couple_id::text || '/%')
);

create index if not exists moments_couple_idx on public.moments (couple_id, happened_on desc);

alter table public.moments enable row level security;
drop policy if exists "moments: couple all" on public.moments;
create policy "moments: couple all" on public.moments
  for all using (couple_id = public.my_couple_id()) with check (couple_id = public.my_couple_id());

-- ---------------------------------------------------------------------------
-- Капсула времени: письмо партнёру, которое откроется в выбранный день
-- ---------------------------------------------------------------------------
create table if not exists public.capsules (
  id          uuid primary key default gen_random_uuid(),
  couple_id   uuid not null references public.couples (id) on delete cascade,
  author_id   uuid not null default auth.uid() references auth.users (id) on delete cascade,
  body        text not null check (length(body) between 1 and 5000),
  open_on     date not null,
  created_at  timestamptz not null default now()
);

alter table public.capsules enable row level security;
-- Читать таблицу напрямую может только автор; получатель видит письма через capsule_list(),
-- который отдаёт текст только после даты открытия.
drop policy if exists "capsules: author read" on public.capsules;
drop policy if exists "capsules: author insert" on public.capsules;
drop policy if exists "capsules: author delete" on public.capsules;
create policy "capsules: author read" on public.capsules for select using (author_id = auth.uid());
create policy "capsules: author insert" on public.capsules
  for insert with check (author_id = auth.uid() and couple_id = public.my_couple_id() and open_on > current_date);
create policy "capsules: author delete" on public.capsules for delete using (author_id = auth.uid());

create or replace function public.capsule_list()
returns table (id uuid, author_id uuid, open_on date, created_at timestamptz, is_open boolean, body text)
language sql
stable
security definer set search_path = public
as $$
  select c.id, c.author_id, c.open_on, c.created_at,
         c.open_on <= (now() at time zone cp.timezone)::date as is_open,
         case when c.author_id = auth.uid() or c.open_on <= (now() at time zone cp.timezone)::date then c.body end as body
  from public.capsules c
  join public.couples cp on cp.id = c.couple_id
  where c.couple_id = public.my_couple_id()
  order by c.open_on desc, c.created_at desc;
$$;

-- ---------------------------------------------------------------------------
-- Игра «Кто лучше знает»: один отвечает о себе, второй угадывает
-- ---------------------------------------------------------------------------
create table if not exists public.game_rounds (
  id            uuid primary key default gen_random_uuid(),
  couple_id     uuid not null references public.couples (id) on delete cascade,
  subject_id    uuid not null default auth.uid() references auth.users (id) on delete cascade,
  question_idx  integer not null,
  guess         integer,
  correct       boolean,
  guessed_at    timestamptz,
  created_at    timestamptz not null default now()
);

create index if not exists game_rounds_couple_idx on public.game_rounds (couple_id, created_at desc);

-- Ответ загадавшего лежит отдельно: партнёр не видит его, пока не угадает.
create table if not exists public.game_secrets (
  round_id  uuid primary key references public.game_rounds (id) on delete cascade,
  answer    integer not null
);

alter table public.game_rounds enable row level security;
alter table public.game_secrets enable row level security;

drop policy if exists "game: couple read" on public.game_rounds;
drop policy if exists "game: own insert" on public.game_rounds;
create policy "game: couple read" on public.game_rounds for select using (couple_id = public.my_couple_id());
create policy "game: own insert" on public.game_rounds
  for insert with check (subject_id = auth.uid() and couple_id = public.my_couple_id() and guess is null and guessed_at is null);

drop policy if exists "game secrets: visible after guess" on public.game_secrets;
drop policy if exists "game secrets: subject insert" on public.game_secrets;
create policy "game secrets: visible after guess" on public.game_secrets for select using (
  exists (
    select 1 from public.game_rounds r
    where r.id = round_id and r.couple_id = public.my_couple_id() and (r.subject_id = auth.uid() or r.guessed_at is not null)
  )
);
create policy "game secrets: subject insert" on public.game_secrets for insert with check (
  exists (select 1 from public.game_rounds r where r.id = round_id and r.subject_id = auth.uid() and r.guessed_at is null)
);

-- Угадать: только партнёр загадавшего и только один раз.
create or replace function public.game_guess(round_id uuid, choice integer)
returns json
language plpgsql
security definer set search_path = public
as $$
declare
  r public.game_rounds;
  secret integer;
begin
  select * into r from public.game_rounds where id = round_id and couple_id = public.my_couple_id() for update;
  if r.id is null then raise exception 'round not found'; end if;
  if r.subject_id = auth.uid() then raise exception 'cannot guess own round'; end if;
  if r.guessed_at is not null then raise exception 'already guessed'; end if;
  select answer into secret from public.game_secrets where game_secrets.round_id = r.id;
  if secret is null then raise exception 'round not ready'; end if;

  update public.game_rounds
     set guess = choice, correct = (choice = secret), guessed_at = now()
   where id = r.id;
  return json_build_object('correct', choice = secret, 'answer', secret);
end;
$$;

-- ---------------------------------------------------------------------------
-- Журнал напоминаний (чтобы не прислать одно и то же дважды)
-- ---------------------------------------------------------------------------
create table if not exists public.reminder_log (
  couple_id  uuid not null references public.couples (id) on delete cascade,
  kind       text not null,
  ref        text not null default '',
  day        date not null,
  sent_at    timestamptz not null default now(),
  primary key (couple_id, kind, ref, day)
);
alter table public.reminder_log enable row level security;
revoke all on public.reminder_log from anon, authenticated;

-- ---------------------------------------------------------------------------
-- Уведомления о новом раунде и разгаданном ответе
-- ---------------------------------------------------------------------------
drop trigger if exists notify_on_game_round on public.game_rounds;
create trigger notify_on_game_round
  after insert on public.game_rounds
  for each row execute function public.notify_partner();

drop trigger if exists notify_on_game_guess on public.game_rounds;
create trigger notify_on_game_guess
  after update of guessed_at on public.game_rounds
  for each row when (old.guessed_at is null and new.guessed_at is not null)
  execute function public.notify_partner();

-- ---------------------------------------------------------------------------
-- Realtime
-- ---------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['moments', 'game_rounds', 'game_secrets', 'activity_days'] loop
    if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = t) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
  end loop;
end;
$$;

-- Своё имя для партнёра («Зайка», «Солнце»): показывается только у того, кто его задал.
alter table public.profiles add column if not exists partner_nickname text;

alter table public.profiles drop constraint if exists profiles_partner_nickname_len;
alter table public.profiles add constraint profiles_partner_nickname_len check (partner_nickname is null or length(partner_nickname) <= 30);

-- Расширенные уведомления (с настройками по видам) и обои в чате.
-- Применить после 0001–0009: SQL Editor → вставить файл → Run.

-- Какие уведомления присылать: { "reactions": false, ... } — отсутствующий ключ = включено.
alter table public.profiles add column if not exists notify_prefs jsonb not null default '{}'::jsonb;

-- Обои чата: id готовых обоев ('hearts', 'night', …) или 'photo:<путь в chat-media>'.
alter table public.profiles add column if not exists chat_wallpaper text;
alter table public.profiles drop constraint if exists profiles_chat_wallpaper_check;
alter table public.profiles add constraint profiles_chat_wallpaper_check check (
  chat_wallpaper is null
  or chat_wallpaper in ('default', 'hearts', 'night', 'clouds', 'paws', 'sunset', 'lavender')
  or (chat_wallpaper like 'photo:%' and couple_id is not null and chat_wallpaper like 'photo:' || couple_id::text || '/%')
);

-- Уведомления о новых моментах, капсулах, датах и пунктах списков.
drop trigger if exists notify_on_moment on public.moments;
create trigger notify_on_moment after insert on public.moments
  for each row execute function public.notify_partner();

drop trigger if exists notify_on_capsule on public.capsules;
create trigger notify_on_capsule after insert on public.capsules
  for each row execute function public.notify_partner();

drop trigger if exists notify_on_event on public.events;
create trigger notify_on_event after insert on public.events
  for each row execute function public.notify_partner();

drop trigger if exists notify_on_list_item on public.list_items;
create trigger notify_on_list_item after insert on public.list_items
  for each row execute function public.notify_partner();

-- Реакции: та же функция, плюс уведомление автору сообщения, когда партнёр ставит реакцию.
create or replace function public.react_message(message_id uuid, emoji text)
returns jsonb
language plpgsql
security definer set search_path = public
as $$
declare
  result jsonb;
  sender uuid;
begin
  if auth.uid() is null then
    raise exception 'not authenticated';
  end if;
  if emoji is not null and (length(emoji) = 0 or length(emoji) > 16) then
    raise exception 'bad emoji';
  end if;

  update public.messages m
     set reactions = case
       when emoji is null or m.reactions ->> auth.uid()::text = emoji then m.reactions - auth.uid()::text
       else m.reactions || jsonb_build_object(auth.uid()::text, emoji)
     end
   where m.id = message_id
     and m.couple_id = public.my_couple_id()
  returning m.reactions, m.sender_id into result, sender;

  if result is null then
    raise exception 'message not found';
  end if;

  -- Реакция поставлена (а не снята) на чужое сообщение — сообщаем автору.
  if sender <> auth.uid() and result ->> auth.uid()::text is not null then
    begin
      perform net.http_post(
        url := 'https://ksuamdunohzzstukmktj.supabase.co/functions/v1/notify',
        body := jsonb_build_object('table', 'reaction', 'id', message_id, 'actor', auth.uid()),
        headers := jsonb_build_object('Content-Type', 'application/json')
      );
    exception when others then
      null; -- уведомление не должно мешать реакции
    end;
  end if;
  return result;
end;
$$;

-- Игра «Кто лучше знает»: свой вопрос, который ещё не угадали, можно отменить или изменить ответ.
-- Удалять раунд может только тот, кто его загадал, и только до догадки (секрет удаляется каскадом).
drop policy if exists "game: cancel before guess" on public.game_rounds;
create policy "game: cancel before guess" on public.game_rounds
  for delete using (subject_id = auth.uid() and couple_id = public.my_couple_id() and guessed_at is null);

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
