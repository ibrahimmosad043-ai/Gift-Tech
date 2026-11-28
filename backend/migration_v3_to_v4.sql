-- ترقية من الإصدار 3 للإصدار 4: الدفع الإلكتروني (شغّله بس لو كنت شغّلت schema.sql قبل كده)
alter table public.orders add column if not exists payment_status text not null default 'unpaid'
  check (payment_status in ('unpaid','paid','failed','refunded'));
alter table public.orders add column if not exists payment_ref text;
alter table public.orders add column if not exists paid_at timestamptz;

create or replace function public.order_payment_status(p_code text) returns text
language sql security definer stable set search_path = public as
$$ select payment_status from public.orders where code = p_code $$;
grant execute on function public.order_payment_status(text) to anon, authenticated;

-- لو عندك طلبات تجريبية قديمة وعايزها تتحسب مدفوعة، شغّل السطر ده:
-- update public.orders set payment_status = 'paid' where payment_status = 'unpaid';
