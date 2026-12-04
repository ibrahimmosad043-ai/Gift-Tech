-- TADAA: تحديث الاسم القديم في الداتا بيز (شغّله مرة واحدة في Supabase ← SQL Editor)
update public.categories set name_ar = 'TADAA Box', name_en = 'TADAA Box' where id = 'gtbox';
update public.stores
   set name = 'TADAA Box', description = 'بوكسات TADAA الجاهزة من تجميعنا وتغليفنا.'
 where category_id = 'gtbox' and name ilike 'Gift Tech%';
