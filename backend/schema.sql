-- =====================================================================
-- TADAA: قاعدة البيانات الكاملة (الإصدار 6)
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
  ('makeup','ميك أب','Makeup'),('candles','شموع','Candles'),
  ('gtbox','TADAA Box','TADAA Box')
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

-- ---------- 7) متجر TADAA Box (بتديره إنت من لوحة الإدارة) ----------
insert into public.stores (name, category_id, city, description, commission, status)
select 'TADAA Box', 'gtbox', 'القاهرة', 'بوكسات TADAA الجاهزة من تجميعنا وتغليفنا.', 100, 'on'
where not exists (select 1 from public.stores where category_id = 'gtbox');


-- =====================================================================
-- v6: موافقة المتاجر، رسوم التوصيل، حدود الاستخدام، طلبات المتجر
-- =====================================================================
-- TADAA: ترقية من v5 إلى v6  (شغّله مرة واحدة في Supabase ← SQL Editor)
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


-- =====================================================================
-- v7: الـ Workflow الأوتوماتيك (إدارة بالاستثناء)
-- TADAA: ترقية من v6 إلى v7  (شغّله مرة واحدة في Supabase ← SQL Editor)
-- اللي بيضيفه:
--   1) رقم طلب TD-104 + طلبات فرعية لكل متجر (TD-104-A / TD-104-B) بتتقسم أوتوماتيك أول ما الدفع يتأكد
--   2) مخزون لايف: stock + هامش أمان (buffer) + منتجات "بدون موقع" بمخزون محجوز + نوع الربط (manual/shopify/woocommerce)
--   3) المتجر يأكد "جاهز للاستلام" من بوابته
--   4) الـ Hub: مسح QR (hub_scan) ← أول ما كل الأجزاء توصل الطلب بيبقى "جاهز للتغليف"، وبعدين "تم التغليف" بصورة، ومانيفست المندوب
--   5) لينك تتبع للعميل (token) من غير بيانات شخصية
--   6) تقييم بعد التسليم
--   7) تنبيه التأخير SLA الساعة 5 مساءً (sla_alerts)
--   8) صلاحية Hub (hub_users) تتدار من الأدمن
-- =====================================================================

-- ---------- 1) أرقام الطلبات والتتبع ----------
create sequence if not exists public.order_seq start 104;
alter table public.orders add column if not exists track_token text unique default replace(gen_random_uuid()::text,'-','');
alter table public.orders add column if not exists delivered_at timestamptz;
alter table public.orders add column if not exists packed_photo text;
alter table public.orders add column if not exists packed_at timestamptz;
alter table public.orders add column if not exists review_sent_at timestamptz;
update public.orders set track_token = replace(gen_random_uuid()::text,'-','') where track_token is null;

-- ---------- 2) المخزون والربط ----------
alter table public.products add column if not exists stock int check (stock is null or stock >= 0);   -- null = غير محدود
alter table public.products add column if not exists buffer int not null default 1 check (buffer >= 0);  -- هامش أمان
alter table public.products add column if not exists external_id text;
alter table public.stores   add column if not exists integration text not null default 'manual'
  check (integration in ('manual','shopify','woocommerce'));
alter table public.stores   add column if not exists has_site boolean not null default true;  -- false = بدون موقع (مخزون محجوز عندنا)
alter table public.stores   add column if not exists courier text default 'bosta';

-- مفاتيح الربط الخارجي: محدش يقراها غير الأدمن (والـ Edge Functions بالـ service role)
create table if not exists public.store_integrations (
  store_id uuid primary key references public.stores(id) on delete cascade,
  base_url text, api_key text, last_sync timestamptz, last_error text
);
alter table public.store_integrations enable row level security;
drop policy if exists "integrations admin" on public.store_integrations;
create policy "integrations admin" on public.store_integrations for all using (public.is_admin()) with check (public.is_admin());

-- ---------- 3) صلاحية Hub ----------
create table if not exists public.hub_users (user_id uuid primary key references auth.users(id) on delete cascade);
alter table public.hub_users enable row level security;
create or replace function public.is_hub() returns boolean
language sql security definer stable set search_path = public as $$
  select exists (select 1 from public.hub_users where user_id = auth.uid()) or public.is_admin()
$$;
drop policy if exists "hub self" on public.hub_users;
create policy "hub self" on public.hub_users for select using (user_id = auth.uid() or public.is_admin());

create or replace function public.admin_set_hub(p_email text, p_on boolean) returns void
language plpgsql security definer set search_path = public, auth as $$
declare v uuid;
begin
  if not public.is_admin() then raise exception 'للأدمن بس'; end if;
  select id into v from auth.users where lower(email) = lower(trim(p_email));
  if v is null then raise exception 'مفيش حساب بالإيميل ده. لازم يسجّل الأول.'; end if;
  if p_on then insert into public.hub_users(user_id) values (v) on conflict do nothing;
  else delete from public.hub_users where user_id = v; end if;
end $$;
revoke execute on function public.admin_set_hub(text,boolean) from public, anon;
grant execute on function public.admin_set_hub(text,boolean) to authenticated;

-- ---------- 4) الطلبات الفرعية ----------
create table if not exists public.sub_orders (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id) on delete cascade,
  store_id uuid not null references public.stores(id) on delete cascade,
  code text not null unique,                       -- TD-104-A
  status text not null default 'pending' check (status in ('pending','ready','at_hub','missing')),
  ready_at timestamptz, arrived_at timestamptz,
  created_at timestamptz not null default now(),
  unique (order_id, store_id)
);
create index if not exists sub_orders_store_idx on public.sub_orders(store_id);
alter table public.sub_orders enable row level security;
drop policy if exists "sub read" on public.sub_orders;
create policy "sub read" on public.sub_orders for select using (
  public.is_hub() or exists (select 1 from public.stores s where s.id = store_id and s.owner = auth.uid()));
alter table public.order_items add column if not exists sub_id uuid references public.sub_orders(id) on delete set null;

-- ---------- 5) place_order: كود TD- + فحص المخزون مع هامش الأمان ----------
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
  v_code := 'TD-' || nextval('public.order_seq');
  insert into public.orders (code,user_id,client_name,client_phone,client_email,address,deliver_date,slot,wrap_ar,wrap_en,wrap_fee,card_msg,delivery_zone,delivery_fee)
  values (v_code, auth.uid(), trim(p_name), p_phone, p_email, trim(p_addr), p_date, p_slot, v_wa, v_we, v_fee, left(p_msg, 500), p_zone, v_dfee)
  returning id into v_id;
  for r in
    select p.id as pid, p.name, p.price, p.category_id, p.stock, p.buffer, s.id as sid, s.name as sname, s.commission,
           left(coalesce(u.e->>'opt',''), 120) as opt
    from jsonb_array_elements(p_items) as u(e)
    join public.products p on p.id = (u.e->>'id')::uuid and p.available
    join public.stores s on s.id = p.store_id and s.status = 'on'
  loop
    -- هامش الأمان: لو المخزون المتبقي أقل من أو يساوي الهامش، المنتج يعتبر غير متاح
    if r.stock is not null and r.stock - r.buffer < 1 then
      raise exception 'المنتج "%" خلص من المخزون', r.name;
    end if;
    insert into public.order_items (order_id,product_id,store_id,store_name,name,price,category_id,options,commission_pct)
    values (v_id, r.pid, r.sid, r.sname, r.name, r.price, r.category_id, nullif(r.opt,''), r.commission);
    v_sum := v_sum + r.price; v_n := v_n + 1;
  end loop;
  if v_n <> jsonb_array_length(p_items) then raise exception 'في منتج في البوكس مبقاش متاح'; end if;
  update public.orders set total = v_sum + v_fee + v_dfee where id = v_id;
  return v_code;
end $$;

-- ---------- 6) أول ما الدفع يتأكد: قسّم الطلب + اخصم المخزون ----------
create or replace function public.on_order_paid() returns trigger
language plpgsql security definer set search_path = public as $$
declare s record; v_sub uuid; n int := 0;
begin
  if new.payment_status = 'paid' and old.payment_status is distinct from 'paid'
     and not exists (select 1 from public.sub_orders where order_id = new.id) then
    for s in select distinct store_id from public.order_items where order_id = new.id and store_id is not null order by 1 loop
      n := n + 1;
      insert into public.sub_orders (order_id, store_id, code)
      values (new.id, s.store_id, new.code || '-' || chr(64 + n)) returning id into v_sub;
      update public.order_items set sub_id = v_sub where order_id = new.id and store_id = s.store_id;
    end loop;
    update public.products p set stock = greatest(0, p.stock - c.q)
    from (select product_id, count(*)::int q from public.order_items where order_id = new.id and product_id is not null group by 1) c
    where p.id = c.product_id and p.stock is not null;
  end if;
  return new;
end $$;
drop trigger if exists on_order_paid_trg on public.orders;
create trigger on_order_paid_trg after update of payment_status on public.orders
  for each row execute function public.on_order_paid();

-- وقت التسليم الفعلي
create or replace function public.stamp_delivered() returns trigger
language plpgsql as $$
begin
  if new.status = 'delivered' and old.status is distinct from 'delivered' then new.delivered_at := now(); end if;
  return new;
end $$;
drop trigger if exists stamp_delivered_trg on public.orders;
create trigger stamp_delivered_trg before update of status on public.orders
  for each row execute function public.stamp_delivered();

-- ---------- 7) المتجر: طلباته (بكود فرعي) + تأكيد الجاهزية ----------
drop function if exists public.store_orders();
create or replace function public.store_orders()
returns table (code text, deliver_date date, slot text, order_status text, paid_at timestamptz,
               item text, options text, price numeric, sub_id uuid, sub_code text, sub_status text)
language sql security definer stable set search_path = public as $$
  select o.code, o.deliver_date, o.slot, o.status, o.paid_at, i.name, i.options, i.price, b.id, b.code, b.status
  from public.order_items i
  join public.orders o on o.id = i.order_id
  join public.stores s on s.id = i.store_id
  left join public.sub_orders b on b.id = i.sub_id
  where s.owner = auth.uid() and o.payment_status = 'paid' and o.status <> 'cancelled'
  order by o.paid_at desc nulls last
  limit 300
$$;
revoke execute on function public.store_orders() from public, anon;
grant execute on function public.store_orders() to authenticated;

create or replace function public.store_mark_ready(p_sub uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  update public.sub_orders b set status = 'ready', ready_at = now()
  where b.id = p_sub and b.status = 'pending'
    and exists (select 1 from public.stores s where s.id = b.store_id and s.owner = auth.uid());
  if not found then raise exception 'مش قادر أحدّث الطلب ده'; end if;
  update public.orders o set status = 'collect' where o.status = 'new'
    and o.id = (select order_id from public.sub_orders where id = p_sub);
end $$;
revoke execute on function public.store_mark_ready(uuid) from public, anon;
grant execute on function public.store_mark_ready(uuid) to authenticated;

-- ---------- 8) الـ Hub ----------
-- مسح QR الجزء: بيسجّل وصوله، ولو كل الأجزاء وصلت الطلب يتحول لـ "pack" (جاهز للتغليف)
create or replace function public.hub_scan(p_code text) returns text
language plpgsql security definer set search_path = public as $$
declare b record; v_left int;
begin
  if not public.is_hub() then raise exception 'للـ Hub بس'; end if;
  select * into b from public.sub_orders where upper(code) = upper(trim(p_code));
  if b.id is null then raise exception 'الكود ده مش موجود'; end if;
  update public.sub_orders set status = 'at_hub', arrived_at = coalesce(arrived_at, now()) where id = b.id;
  select count(*) into v_left from public.sub_orders where order_id = b.order_id and status <> 'at_hub';
  if v_left = 0 then
    update public.orders set status = 'pack' where id = b.order_id and status in ('new','collect');
    return 'all';
  end if;
  return 'partial:' || v_left;
end $$;
revoke execute on function public.hub_scan(text) from public, anon;
grant execute on function public.hub_scan(text) to authenticated;

-- قايمة الـ Hub: الأجزاء والطلبات (من غير بيانات العميل الشخصية، غير الاسم الأول)
create or replace function public.hub_queue()
returns table (order_code text, status text, deliver_date date, slot text, first_name text, wrap_ar text, wrap_en text,
               card_msg text, sub_code text, sub_status text, store_name text)
language sql security definer stable set search_path = public as $$
  select o.code, o.status, o.deliver_date, o.slot, split_part(o.client_name,' ',1), o.wrap_ar, o.wrap_en,
         o.card_msg, b.code, b.status, s.name
  from public.sub_orders b
  join public.orders o on o.id = b.order_id
  join public.stores s on s.id = b.store_id
  where public.is_hub() and o.payment_status = 'paid' and o.status in ('new','collect','pack','ship')
  order by o.deliver_date nulls last, o.code, b.code
$$;
revoke execute on function public.hub_queue() from public, anon;
grant execute on function public.hub_queue() to authenticated;

-- تم التغليف: صورة الباكج + الطلب يبقى جاهز للمندوب
create or replace function public.hub_packed(p_order text, p_photo text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_hub() then raise exception 'للـ Hub بس'; end if;
  update public.orders set status = 'ship', packed_photo = nullif(left(p_photo,500),''), packed_at = now()
  where code = p_order and status = 'pack';
  if not found then raise exception 'الطلب لسه مش جاهز للتغليف (في أجزاء ناقصة)'; end if;
end $$;
revoke execute on function public.hub_packed(text,text) from public, anon;
grant execute on function public.hub_packed(text,text) to authenticated;

-- مانيفست المندوب: الطلبات الجاهزة للشحن بالعنوان والتليفون
create or replace function public.courier_manifest()
returns table (code text, client_name text, client_phone text, address text, delivery_zone text, deliver_date date, slot text, total numeric)
language sql security definer stable set search_path = public as $$
  select o.code, o.client_name, o.client_phone, o.address, o.delivery_zone, o.deliver_date, o.slot, o.total
  from public.orders o where public.is_hub() and o.status = 'ship' order by o.deliver_date nulls last, o.code
$$;
revoke execute on function public.courier_manifest() from public, anon;
grant execute on function public.courier_manifest() to authenticated;

-- ---------- 9) تتبع العميل (بالـ token، من غير أي بيانات شخصية) ----------
create or replace function public.track_order(p_token text)
returns table (code text, status text, deliver_date date, slot text, parts_total int, parts_ready int, packed_photo text, delivered_at timestamptz)
language sql security definer stable set search_path = public as $$
  select o.code, o.status, o.deliver_date, o.slot,
         (select count(*)::int from public.sub_orders b where b.order_id = o.id),
         (select count(*)::int from public.sub_orders b where b.order_id = o.id and b.status = 'at_hub'),
         o.packed_photo, o.delivered_at
  from public.orders o where o.track_token = p_token and length(p_token) >= 20
$$;
grant execute on function public.track_order(text) to anon, authenticated;

-- ---------- 10) التقييمات ----------
create table if not exists public.reviews (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null unique references public.orders(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  rating int not null check (rating between 1 and 5),
  comment text, created_at timestamptz not null default now()
);
alter table public.reviews enable row level security;
drop policy if exists "reviews read" on public.reviews;
create policy "reviews read" on public.reviews for select using (user_id = auth.uid() or public.is_admin());
create or replace function public.submit_review(p_code text, p_rating int, p_comment text) returns void
language plpgsql security definer set search_path = public as $$
declare v uuid;
begin
  select id into v from public.orders where code = p_code and user_id = auth.uid() and status = 'delivered';
  if v is null then raise exception 'تقدر تقيّم بعد ما الطلب يتسلّم'; end if;
  insert into public.reviews (order_id, user_id, rating, comment) values (v, auth.uid(), p_rating, left(p_comment, 600))
  on conflict (order_id) do update set rating = excluded.rating, comment = excluded.comment;
end $$;
revoke execute on function public.submit_review(text,int,text) from public, anon;
grant execute on function public.submit_review(text,int,text) to authenticated;

-- ---------- 11) تنبيهات التأخير (SLA) ----------
-- بعد الساعة 5 مساءً بتوقيت القاهرة: أي جزء لسه مش واصل الـ Hub لطلب ميعاده النهارده أو بكره = تنبيه
create or replace function public.sla_alerts()
returns table (order_code text, sub_code text, store_name text, sub_status text, deliver_date date, hours_waiting numeric)
language sql security definer stable set search_path = public as $$
  select o.code, b.code, s.name, b.status, o.deliver_date, round(extract(epoch from now() - o.paid_at)/3600, 1)
  from public.sub_orders b
  join public.orders o on o.id = b.order_id
  join public.stores s on s.id = b.store_id
  where public.is_hub() and b.status in ('pending','ready') and o.status in ('new','collect')
    and (
      (now() at time zone 'Africa/Cairo')::time >= time '17:00'
      and o.deliver_date <= ((now() at time zone 'Africa/Cairo')::date + 1)
      or now() - o.paid_at > interval '2 hours' and b.status = 'pending'
    )
  order by o.deliver_date nulls last, o.paid_at
$$;
revoke execute on function public.sla_alerts() from public, anon;
grant execute on function public.sla_alerts() to authenticated;

-- ---------- 12) كشف حساب بسيط (ledger) ----------
create or replace view public.ledger with (security_invoker = true) as
select i.store_id, o.code as order_code, i.name as item, i.price,
       round(i.price * (100 - i.commission_pct) / 100, 2) as owed_to_store, o.delivered_at
from public.order_items i join public.orders o on o.id = i.order_id
where o.status = 'delivered' and o.payment_status = 'paid';

-- طلبات المنتجات اللي العملاء بيدوروا عليها (خيار "أخرى" في تفضل أنواع معينة)
create table if not exists public.product_requests(
  id bigint generated always as identity primary key,
  user_id uuid default auth.uid(),
  text text not null check (char_length(text) between 2 and 80),
  created_at timestamptz not null default now()
);
alter table public.product_requests enable row level security;
drop policy if exists pr_insert on public.product_requests;
create policy pr_insert on public.product_requests for insert to anon, authenticated with check (true);
drop policy if exists pr_select on public.product_requests;
create policy pr_select on public.product_requests for select to authenticated using (public.is_admin());
grant insert on public.product_requests to anon, authenticated;
grant select on public.product_requests to authenticated;

-- ================= Box enhancement: إضافات للبوكس (ورد / شوكولاتة / ألعاب كروت / بلانرز) =================
create table if not exists public.box_addons(
  id text primary key, name_ar text not null, name_en text not null,
  price numeric not null check (price >= 0), active boolean not null default true, sort int not null default 0);
alter table public.box_addons enable row level security;
drop policy if exists addons_read on public.box_addons;
create policy addons_read on public.box_addons for select to anon, authenticated using (true);
drop policy if exists addons_admin on public.box_addons;
create policy addons_admin on public.box_addons for all to authenticated using (public.is_admin()) with check (public.is_admin());
grant select on public.box_addons to anon, authenticated;
grant insert, update, delete on public.box_addons to authenticated;
-- الأسعار هنا مبدئية: عدّلها من Table Editor أو بـ update
insert into public.box_addons(id,name_ar,name_en,price,sort) values
 ('flowers','ورد','Flowers',150,1),
 ('chocolate','شوكولاتة','Chocolate',90,2),
 ('cards','ألعاب كروت','Card games',120,3),
 ('planner','بلانر','Planner',100,4)
on conflict (id) do nothing;
alter table public.orders add column if not exists addons jsonb not null default '[]'::jsonb;
alter table public.orders add column if not exists addons_fee numeric not null default 0;
drop function if exists public.place_order(text,text,text,text,date,text,text,text,jsonb,text);
create or replace function public.place_order(
  p_name text, p_addr text, p_phone text, p_email text, p_date date, p_slot text,
  p_wrap text, p_msg text, p_items jsonb, p_zone text, p_addons text[] default '{}'
) returns text language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_code text; v_fee numeric := 0; v_wa text; v_we text; v_sum numeric := 0; v_n int := 0;
        v_dfee numeric; r record; v_ad jsonb; v_adf numeric;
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
  select coalesce(jsonb_agg(jsonb_build_object('id',id,'ar',name_ar,'en',name_en,'price',price) order by sort),'[]'::jsonb), coalesce(sum(price),0)
    into v_ad, v_adf from public.box_addons where active and id = any(coalesce(p_addons,'{}'));
  v_code := 'TD-' || nextval('public.order_seq');
  insert into public.orders (code,user_id,client_name,client_phone,client_email,address,deliver_date,slot,wrap_ar,wrap_en,wrap_fee,card_msg,delivery_zone,delivery_fee,addons,addons_fee)
  values (v_code, auth.uid(), trim(p_name), p_phone, p_email, trim(p_addr), p_date, p_slot, v_wa, v_we, v_fee, left(p_msg, 500), p_zone, v_dfee, v_ad, v_adf)
  returning id into v_id;
  for r in
    select p.id as pid, p.name, p.price, p.category_id, p.stock, p.buffer, s.id as sid, s.name as sname, s.commission,
           left(coalesce(u.e->>'opt',''), 120) as opt
    from jsonb_array_elements(p_items) as u(e)
    join public.products p on p.id = (u.e->>'id')::uuid and p.available
    join public.stores s on s.id = p.store_id and s.status = 'on'
  loop
    -- هامش الأمان: لو المخزون المتبقي أقل من أو يساوي الهامش، المنتج يعتبر غير متاح
    if r.stock is not null and r.stock - r.buffer < 1 then
      raise exception 'المنتج "%" خلص من المخزون', r.name;
    end if;
    insert into public.order_items (order_id,product_id,store_id,store_name,name,price,category_id,options,commission_pct)
    values (v_id, r.pid, r.sid, r.sname, r.name, r.price, r.category_id, nullif(r.opt,''), r.commission);
    v_sum := v_sum + r.price; v_n := v_n + 1;
  end loop;
  if v_n <> jsonb_array_length(p_items) then raise exception 'في منتج في البوكس مبقاش متاح'; end if;
  update public.orders set total = v_sum + v_fee + v_dfee + v_adf where id = v_id;
  return v_code;
end $$;
revoke execute on function public.place_order(text,text,text,text,date,text,text,text,jsonb,text,text[]) from public, anon;
grant execute on function public.place_order(text,text,text,text,date,text,text,text,jsonb,text,text[]) to authenticated;

drop function if exists public.hub_queue();
create or replace function public.hub_queue()
returns table (order_code text, status text, deliver_date date, slot text, first_name text, wrap_ar text, wrap_en text,
               card_msg text, sub_code text, sub_status text, store_name text, addons jsonb)
language sql security definer stable set search_path = public as $$
  select o.code, o.status, o.deliver_date, o.slot, split_part(o.client_name,' ',1), o.wrap_ar, o.wrap_en,
         o.card_msg, b.code, b.status, s.name, o.addons
  from public.sub_orders b
  join public.orders o on o.id = b.order_id
  join public.stores s on s.id = b.store_id
  where public.is_hub() and o.payment_status = 'paid' and o.status in ('new','collect','pack','ship')
  order by o.deliver_date nulls last, o.code, b.code
$$;
revoke execute on function public.hub_queue() from public, anon;
grant execute on function public.hub_queue() to authenticated;
