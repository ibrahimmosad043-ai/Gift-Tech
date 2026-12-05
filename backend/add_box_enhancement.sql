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
