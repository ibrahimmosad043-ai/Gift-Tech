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
