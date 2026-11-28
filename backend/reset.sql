-- Gift Tech: مسح كل جداول المشروع ودواله (للمشروع الجديد اللي لسه مفيش فيه بيانات حقيقية)
-- شغّله في SQL Editor، وبعده شغّل schema.sql كله مرة واحدة.
-- تحذير: بيمسح كل اللي في schema public (الجداول والبيانات). متشغّلوش لو عندك بيانات عايزها.
drop schema public cascade;
create schema public;
grant usage on schema public to postgres, anon, authenticated, service_role;
grant all on schema public to postgres, service_role;
alter default privileges in schema public grant all on tables to postgres, anon, authenticated, service_role;
alter default privileges in schema public grant all on functions to postgres, anon, authenticated, service_role;
alter default privileges in schema public grant all on sequences to postgres, anon, authenticated, service_role;
drop policy if exists "product images read" on storage.objects;
drop policy if exists "product images upload" on storage.objects;
drop policy if exists "product images delete" on storage.objects;
