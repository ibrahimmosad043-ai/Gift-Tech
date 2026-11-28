-- ترقية من الإصدار 2 للإصدار 3 (شغّله بس لو كنت شغّلت schema.sql القديم قبل كده)
alter table public.products    add column if not exists description text;
alter table public.products    add column if not exists collection text;
alter table public.products    add column if not exists sizes  text[] not null default '{}';
alter table public.products    add column if not exists colors text[] not null default '{}';
alter table public.stores      add column if not exists description text;
alter table public.stores      add column if not exists logo_url text;
alter table public.order_items add column if not exists options text;

drop function if exists public.place_order(text,text,text,text,date,text,text,text,uuid[]);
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
  v_code := 'GT' || lpad((floor(random()*900000) + 100000)::int::text, 6, '0');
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

