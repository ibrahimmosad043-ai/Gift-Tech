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
