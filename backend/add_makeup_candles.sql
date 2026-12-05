-- أقسام جديدة: ميك أب وشموع (شغّله مرة واحدة في Supabase ← SQL Editor)
insert into public.categories (id, name_ar, name_en) values
  ('makeup','ميك أب','Makeup'),
  ('candles','شموع','Candles')
on conflict (id) do nothing;
