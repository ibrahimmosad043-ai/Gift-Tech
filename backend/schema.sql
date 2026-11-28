-- =====================================================================
-- Gift Tech: قاعدة البيانات الكاملة (الإصدار 6)
-- الصق الملف ده كله في Supabase > SQL Editor ثم Run (مرة واحدة)
-- =====================================================================

-- ---------- 1) الحسابات ----------
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  role text not null default 'client' check (role in ('client','store')),
  full_name text not null,
  dob date,
  gender text check (gender in ('m','f')),
  marital_status text check (marital_status in ('single','engaged','married','na')),
  wedding_date date,
  phone text,
  email text,
  city text,
  address text,
  remind_via text not null default 'email' check (remind_via in ('email','sms','wa')),
  created_at timestamptz not null default now()
);

-- الأدمن (إنت): بتضيف نفسك يدويًا بعد ما تسجل (شوف SETUP.md)
create table if not exists public.admins (user_id uuid primary key references auth.users(id) on delete cascade);

create or replace function public.is_admin() returns boolean
language sql security definer stable set search_path = public as
$$ select exists (select 1 from public.admins where user_id = auth.uid()) $$;

-- ---------- 2) المناسبات والتذكيرات ----------
create table if not exists public.occasions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  person_name text,
  relation text,
  occasion_type text not null check (occasion_type in ('bd','an','val','grad','hol','other')),
  occasion_date date not null,
  repeats boolean not null default true,
  note text,
  remind_days_before int not null default 7 check (remind_days_before between 0 and 60),
  is_auto boolean not null default false,
  last_reminded_for date,
  created_at timestamptz not null default now()
);
create index if not exists occasions_user_idx on public.occasions(user_id);

-- ---------- 3) الأقسام والمتاجر والمنتجات ----------
create table if not exists public.categories (
  id text primary key,
  name_ar text not null,
  name_en text,
  created_at timestamptz not null default now()
);
insert into public.categories (id, name_ar, name_en) values
  ('clothes','ملابس','Clothing'),('bags','شنط','Bags'),('shoes','أحذية','Shoes'),
  ('skincare','عناية بالبشرة','Skincare'),('watches','ساعات','Watches'),
  ('jewelry','إكسسوارات ومجوهرات','Jewelry and accessories'),('perfume','برفانات','Perfumes'),
  ('gtbox','Gift Tech Box','Gift Tech Box')
on conflict (id) do nothing;

create table if not exists public.stores (
  id uuid primary key default gen_random_uuid(),
  owner uuid unique references auth.users(id) on delete set null,
  name text not null,
  category_id text references public.categories(id),
  city text,
  area text,
  address text,
  phone text,
  email text,
  description text,
  logo_url text,
  commission numeric not null default 15 check (commission between 0 and 100),
  status text not null default 'on' check (status in ('on','off')),
  sample boolean not null default false,
  created_at timestamptz not null default now()
);

create table if not exists public.products (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  name text not null,
  price numeric not null check (price > 0),
  category_id text references public.categories(id),
  image_url text,
  description text,
  collection text,
  sizes text[] not null default '{}',
  colors text[] not null default '{}',
  available boolean not null default true,
  created_at timestamptz not null default now()
);
create index if not exists products_store_idx on public.products(store_id);

-- حماية: صاحب المتجر مايقدرش يغيّر العمولة ولا حالة التفعيل (دول ليك إنت بس)
create or replace function public.guard_store() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is not null and not public.is_admin() then
    if tg_op = 'INSERT' then
      new.commission := 15; new.status := 'on'; new.sample := false; new.owner := auth.uid();
    else
      new.commission := old.commission; new.status := old.status; new.owner := old.owner; new.sample := old.sample;
    end if;
  end if;
  return new;
end $$;
drop trigger if exists guard_store_trg on public.stores;
create trigger guard_store_trg before insert or update on public.stores
  for each row execute function public.guard_store();

-- ---------- 4) الطلبات ----------
create table if not exists public.orders (
  id uuid primary key default gen_random_uuid(),
  code text not null unique,
  user_id uuid references auth.users(id) on delete set null,
  client_name text not null,
  client_phone text,
  client_email text,
  address text not null,
  deliver_date date,
  slot text check (slot in ('am','noon','pm')),
  wrap_ar text, wrap_en text,
  wrap_fee numeric not null default 0,
  card_msg text,
  status text not null default 'new' check (status in ('new','collect','pack','ship','delivered','cancelled')),
  total numeric not null default 0,
  payment_status text not null default 'unpaid' check (payment_status in ('unpaid','paid','failed','refunded')),
  payment_ref text,
  paid_at timestamptz,
  created_at timestamptz not null default now()
);
create table if not exists public.order_items (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id) on delete cascade,
  product_id uuid references public.products(id) on delete set null,
  store_id uuid references public.stores(id) on delete set null,
  store_name text,
  name text not null,
  price numeric not null,
  category_id text,
  options text,
  commission_pct numeric not null default 100
);
create index if not exists order_items_order_idx on public.order_items(order_id);
create table if not exists public.order_events (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id) on delete cascade,
  status text not null,
  at timestamptz not null default now()
);
create table if not exists public.settlements (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  amount numeric not null,
  paid_at timestamptz not null default now()
);

create or replace function public.log_order() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' or new.status is distinct from old.status then
    insert into public.order_events (order_id, status) values (new.id, new.status);
  end if;
  return new;
end $$;
drop trigger if exists log_order_trg on public.orders;
create trigger log_order_trg after insert or update of status on public.orders
  for each row execute function public.log_order();

-- إنشاء الطلب بيتم من هنا بس: الأسعار والعمولة بتتحسب على السيرفر، مش من المتصفح
-- p_items: مصفوفة JSON زي [{"id":"<product uuid>","opt":"مقاس M · لون أسود"}]
create or replace function public.place_order(
  p_name text, p_addr text, p_phone text, p_email text, p_date date, p_slot text,
  p_wrap text, p_msg text, p_items jsonb
) returns text language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_code text; v_fee numeric := 0; v_wa text; v_we text; v_sum numeric := 0; v_n int := 0; r record;
begin
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then raise exception 'البوكس فاضي'; end if;
  if coalesce(trim(p_name),'') = '' or coalesce(trim(p_addr),'') = '' then raise exception 'الاسم والعنوان مطلوبين'; end if;
  if p_slot not in ('am','noon','pm') then raise exception 'ميعاد التسليم غير صحيح'; end if;
  if p_wrap = '60' then v_fee := 60; v_wa := 'شريط ذهبي'; v_we := 'Gold ribbon';
  elsif p_wrap = '90' then v_fee := 90; v_wa := 'بوكس مغناطيسي باسمه'; v_we := 'Magnetic named box';
  else v_fee := 0; v_wa := 'تغليف عادي'; v_we := 'Standard wrap'; end if;
  v_code := 'GT' || upper(substr(replace(gen_random_uuid()::text,'-',''), 1, 10));
  insert into public.orders (code,user_id,client_name,client_phone,client_email,address,deliver_date,slot,wrap_ar,wrap_en,wrap_fee,card_msg)
  values (v_code, auth.uid(), trim(p_name), p_phone, p_email, trim(p_addr), p_date, p_slot, v_wa, v_we, v_fee, p_msg)
  returning id into v_id;
  for r in
    select p.id as pid, p.name, p.price, p.category_id, s.id as sid, s.name as sname, s.commission,
           left(coalesce(u.e->>'opt',''), 120) as opt
    from jsonb_array_elements(p_items) as u(e)
    join public.products p on p.id = (u.e->>'id')::uuid and p.available
    join public.stores s on s.id = p.store_id and s.status = 'on'
  loop
    insert into public.order_items (order_id,product_id,store_id,store_name,name,price,category_id,options,commission_pct)
    values (v_id, r.pid, r.sid, r.sname, r.name, r.price, r.category_id, nullif(r.opt,''), r.commission);
    v_sum := v_sum + r.price; v_n := v_n + 1;
  end loop;
  if v_n <> jsonb_array_length(p_items) then raise exception 'في منتج في البوكس مبقاش متاح'; end if;
  update public.orders set total = v_sum + v_fee where id = v_id;
  return v_code;
end $$;
grant execute on function public.place_order(text,text,text,text,date,text,text,text,jsonb) to anon, authenticated;

-- العميل يتأكد من حالة دفع طلبه بالكود (من غير ما يشوف أي بيانات تانية)
create or replace function public.order_payment_status(p_code text) returns text
language sql security definer stable set search_path = public as
$$ select payment_status from public.orders where code = p_code $$;
grant execute on function public.order_payment_status(text) to anon, authenticated;

-- ---------- 5) قواعد الحماية (RLS) ----------
alter table public.profiles    enable row level security;
alter table public.admins      enable row level security;
alter table public.occasions   enable row level security;
alter table public.categories  enable row level security;
alter table public.stores      enable row level security;
alter table public.products    enable row level security;
alter table public.orders      enable row level security;
alter table public.order_items enable row level security;
alter table public.order_events enable row level security;
alter table public.settlements enable row level security;

-- الحسابات: كل واحد يشوف ويعدّل بياناته بس
create policy "profile read"   on public.profiles for select using (auth.uid() = id or public.is_admin());
create policy "profile insert" on public.profiles for insert with check (auth.uid() = id);
create policy "profile update" on public.profiles for update using (auth.uid() = id) with check (auth.uid() = id);
create policy "admins self"    on public.admins   for select using (user_id = auth.uid());

create policy "occasions own select" on public.occasions for select using (auth.uid() = user_id);
create policy "occasions own insert" on public.occasions for insert with check (auth.uid() = user_id);
create policy "occasions own update" on public.occasions for update using (auth.uid() = user_id) with check (auth.uid() = user_id);
create policy "occasions own delete" on public.occasions for delete using (auth.uid() = user_id);

-- الأقسام: الكل يشوف، والأدمن بس يضيف أو يعدّل أو يحذف
create policy "categories read"   on public.categories for select using (true);
create policy "categories insert" on public.categories for insert with check (public.is_admin());
create policy "categories admin update" on public.categories for update using (public.is_admin());
create policy "categories admin delete" on public.categories for delete using (public.is_admin());

-- المتاجر: العملاء يشوفوا المفعّلة بس، وصاحب المتجر يشوف متجره، والأدمن يشوف الكل
create policy "stores read"   on public.stores for select using (status = 'on' or owner = auth.uid() or public.is_admin());
create policy "stores insert" on public.stores for insert with check (auth.uid() is not null and (owner = auth.uid() or public.is_admin()));
create policy "stores update" on public.stores for update using (owner = auth.uid() or public.is_admin()) with check (owner = auth.uid() or public.is_admin());
create policy "stores delete" on public.stores for delete using (public.is_admin());

-- المنتجات
create policy "products read" on public.products for select using (
  exists (select 1 from public.stores s where s.id = store_id
          and (s.owner = auth.uid() or public.is_admin() or (s.status = 'on' and available))));
create policy "products write" on public.products for all
  using (exists (select 1 from public.stores s where s.id = store_id and (s.owner = auth.uid() or public.is_admin())))
  with check (exists (select 1 from public.stores s where s.id = store_id and (s.owner = auth.uid() or public.is_admin())));

-- الطلبات: العميل يشوف طلباته، والأدمن يشوف ويعدّل الكل. مفيش إنشاء مباشر (بيتم عن place_order)
create policy "orders read"   on public.orders for select using (user_id = auth.uid() or public.is_admin());
create policy "orders admin update" on public.orders for update using (public.is_admin());
create policy "order_items read" on public.order_items for select using (
  public.is_admin() or exists (select 1 from public.orders o where o.id = order_id and o.user_id = auth.uid()));
create policy "order_events read" on public.order_events for select using (
  public.is_admin() or exists (select 1 from public.orders o where o.id = order_id and o.user_id = auth.uid()));
create policy "settlements admin" on public.settlements for all using (public.is_admin()) with check (public.is_admin());

-- ---------- 6) صور المنتجات ----------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('product-images','product-images', true, 2097152, array['image/jpeg','image/png','image/webp'])
on conflict (id) do update set file_size_limit = 2097152, allowed_mime_types = array['image/jpeg','image/png','image/webp'];
create policy "product images read"   on storage.objects for select using (bucket_id = 'product-images');
create policy "product images upload" on storage.objects for insert to authenticated
  with check (bucket_id = 'product-images' and (storage.foldername(name))[1] = auth.uid()::text);
create policy "product images delete" on storage.objects for delete to authenticated
  using (bucket_id = 'product-images' and (storage.foldername(name))[1] = auth.uid()::text);

-- ---------- 7) متجر Gift Tech Box (بتديره إنت من لوحة الإدارة) ----------
insert into public.stores (name, category_id, city, description, commission, status)
select 'Gift Tech Box', 'gtbox', 'القاهرة', 'بوكسات Gift Tech الجاهزة من تجميعنا وتغليفنا.', 100, 'on'
where not exists (select 1 from public.stores where category_id = 'gtbox');


-- =====================================================================
-- v6: موافقة المتاجر، رسوم التوصيل، حدود الاستخدام، طلبات المتجر
-- =====================================================================
-- Gift Tech: ترقية من v5 إلى v6  (شغّله مرة واحدة في Supabase ← SQL Editor)
-- اللي بيضيفه:
--   1) موافقة الأدمن على المتاجر الجديدة (status = 'pending')
--   2) رسوم التوصيل حسب المنطقة (من 50 لـ 100 جنيه) بتتحسب على السيرفر
--   3) حماية place_order: لازم تسجيل دخول + حد أقصى 5 طلبات غير مدفوعة في الساعة
--   4) حد يومي لترشيحات Claude (5 مرات لكل عميل في اليوم)
--   5) دالة store_orders: المتجر يشوف المنتجات المطلوبة منه في الطلبات المدفوعة (من غير بيانات العميل)

-- ---------- 1) موافقة المتاجر ----------
alter table public.stores drop constraint if exists stores_status_check;
alter table public.stores add constraint stores_status_check check (status in ('on','off','pending'));

create or replace function public.guard_store() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is not null and not public.is_admin() then
    if tg_op = 'INSERT' then
      -- المتجر الجديد بيستنى موافقتك قبل ما يظهر للعملاء
      new.commission := 15; new.status := 'pending'; new.sample := false; new.owner := auth.uid();
    else
      new.commission := old.commission; new.status := old.status; new.owner := old.owner; new.sample := old.sample;
    end if;
  end if;
  return new;
end $$;

-- ---------- 2) مناطق ورسوم التوصيل ----------
create table if not exists public.delivery_zones (
  id text primary key,
  name_ar text not null,
  name_en text not null,
  fee numeric not null check (fee between 0 and 500),
  sort int not null default 0
);
insert into public.delivery_zones (id, name_ar, name_en, fee, sort) values
  ('z1', 'القاهرة: وسط البلد، الزمالك، المعادي، مدينة نصر، مصر الجديدة', 'Cairo: Downtown, Zamalek, Maadi, Nasr City, Heliopolis', 50, 1),
  ('z2', 'الجيزة: الدقي، المهندسين، العجوزة، الهرم، فيصل', 'Giza: Dokki, Mohandessin, Agouza, Haram, Faisal', 60, 2),
  ('z3', 'القاهرة الجديدة: التجمع، الرحاب، مدينتي، الشروق', 'New Cairo: Tagamoa, Rehab, Madinaty, Shorouk', 80, 3),
  ('z4', 'الشيخ زايد و6 أكتوبر', 'Sheikh Zayed and 6th of October', 100, 4)
on conflict (id) do nothing;
alter table public.delivery_zones enable row level security;
drop policy if exists "zones read" on public.delivery_zones;
drop policy if exists "zones admin write" on public.delivery_zones;
create policy "zones read" on public.delivery_zones for select using (true);
create policy "zones admin write" on public.delivery_zones for all using (public.is_admin()) with check (public.is_admin());

alter table public.orders add column if not exists delivery_zone text;
alter table public.orders add column if not exists delivery_fee numeric not null default 0;

-- ---------- 3) place_order الجديدة (منطقة التوصيل + حماية من السبام) ----------
drop function if exists public.place_order(text,text,text,text,date,text,text,text,jsonb);
create or replace function public.place_order(
  p_name text, p_addr text, p_phone text, p_email text, p_date date, p_slot text,
  p_wrap text, p_msg text, p_items jsonb, p_zone text
) returns text language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_code text; v_fee numeric := 0; v_wa text; v_we text; v_sum numeric := 0; v_n int := 0;
        v_dfee numeric; r record;
begin
  if auth.uid() is null then raise exception 'سجّل دخولك الأول عشان تكمل الطلب'; end if;
  if (select count(*) from public.orders
        where user_id = auth.uid() and payment_status = 'unpaid' and created_at > now() - interval '1 hour') >= 5 then
    raise exception 'عندك طلبات كتير لسه مدفوعتش. كمّل دفعها الأول أو جرّب بعد شوية.';
  end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then raise exception 'البوكس فاضي'; end if;
  if jsonb_array_length(p_items) > 30 then raise exception 'البوكس كبير جدًا'; end if;
  if coalesce(trim(p_name),'') = '' or coalesce(trim(p_addr),'') = '' then raise exception 'الاسم والعنوان مطلوبين'; end if;
  if p_slot not in ('am','noon','pm') then raise exception 'ميعاد التسليم غير صحيح'; end if;
  select fee into v_dfee from public.delivery_zones where id = p_zone;
  if v_dfee is null then raise exception 'اختار منطقة التوصيل'; end if;
  if p_wrap = '60' then v_fee := 60; v_wa := 'شريط ذهبي'; v_we := 'Gold ribbon';
  elsif p_wrap = '90' then v_fee := 90; v_wa := 'بوكس مغناطيسي باسمه'; v_we := 'Magnetic named box';
  else v_fee := 0; v_wa := 'تغليف عادي'; v_we := 'Standard wrap'; end if;
  v_code := 'GT' || upper(substr(replace(gen_random_uuid()::text,'-',''), 1, 10));
  insert into public.orders (code,user_id,client_name,client_phone,client_email,address,deliver_date,slot,wrap_ar,wrap_en,wrap_fee,card_msg,delivery_zone,delivery_fee)
  values (v_code, auth.uid(), trim(p_name), p_phone, p_email, trim(p_addr), p_date, p_slot, v_wa, v_we, v_fee, left(p_msg, 500), p_zone, v_dfee)
  returning id into v_id;
  for r in
    select p.id as pid, p.name, p.price, p.category_id, s.id as sid, s.name as sname, s.commission,
           left(coalesce(u.e->>'opt',''), 120) as opt
    from jsonb_array_elements(p_items) as u(e)
    join public.products p on p.id = (u.e->>'id')::uuid and p.available
    join public.stores s on s.id = p.store_id and s.status = 'on'
  loop
    insert into public.order_items (order_id,product_id,store_id,store_name,name,price,category_id,options,commission_pct)
    values (v_id, r.pid, r.sid, r.sname, r.name, r.price, r.category_id, nullif(r.opt,''), r.commission);
    v_sum := v_sum + r.price; v_n := v_n + 1;
  end loop;
  if v_n <> jsonb_array_length(p_items) then raise exception 'في منتج في البوكس مبقاش متاح'; end if;
  update public.orders set total = v_sum + v_fee + v_dfee where id = v_id;
  return v_code;
end $$;
revoke execute on function public.place_order(text,text,text,text,date,text,text,text,jsonb,text) from public, anon;
grant execute on function public.place_order(text,text,text,text,date,text,text,text,jsonb,text) to authenticated;

-- ---------- 4) الحد اليومي لترشيحات Claude ----------
create table if not exists public.ai_usage (
  user_id uuid not null references auth.users(id) on delete cascade,
  day date not null,
  n int not null default 0,
  primary key (user_id, day)
);
alter table public.ai_usage enable row level security; -- من غير policies: محدش يقراها غير الدالة

create or replace function public.take_ai_quota(p_user uuid, p_limit int) returns boolean
language plpgsql security definer set search_path = public as $$
declare v_n int;
begin
  insert into public.ai_usage as u (user_id, day, n)
  values (p_user, (now() at time zone 'Africa/Cairo')::date, 1)
  on conflict (user_id, day) do update set n = u.n + 1
    where u.n < p_limit
  returning u.n into v_n;
  return v_n is not null;
end $$;
revoke execute on function public.take_ai_quota(uuid,int) from public, anon, authenticated;
grant execute on function public.take_ai_quota(uuid,int) to service_role;

-- ---------- 5) طلبات المتجر (منتجاته بس، والمدفوعة بس، من غير بيانات العميل) ----------
create or replace function public.store_orders()
returns table (code text, deliver_date date, slot text, order_status text, paid_at timestamptz,
               item text, options text, price numeric)
language sql security definer stable set search_path = public as $$
  select o.code, o.deliver_date, o.slot, o.status, o.paid_at, i.name, i.options, i.price
  from public.order_items i
  join public.orders o on o.id = i.order_id
  join public.stores s on s.id = i.store_id
  where s.owner = auth.uid() and o.payment_status = 'paid'
  order by o.paid_at desc nulls last
  limit 300
$$;
revoke execute on function public.store_orders() from public, anon;
grant execute on function public.store_orders() to authenticated;
