// Edge Function: الساعة 5 مساءً (توقيت القاهرة) بتبعت للأدمن قايمة الأجزاء المتأخرة عن الـ Hub.
// Schedule: 0 15 * * *  (15:00 UTC = 17:00 القاهرة شتاءً). الأسرار: RESEND_API_KEY, FROM_EMAIL, ADMIN_EMAIL
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.45.4";
const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
const esc = (s: unknown) => String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]!));

Deno.serve(async () => {
  const { data: subs, error } = await db.from("sub_orders")
    .select("code, status, stores(name), orders!inner(deliver_date, status, payment_status)")
    .in("status", ["pending", "ready"]).eq("orders.payment_status", "paid").in("orders.status", ["new", "collect"]);
  if (error) return new Response(error.message, { status: 500 });
  const tomorrow = new Date(Date.now() + 24 * 3600 * 1000).toISOString().slice(0, 10);
  const late = (subs ?? []).filter((s: any) => !s.orders.deliver_date || s.orders.deliver_date <= tomorrow);
  if (!late.length) return new Response(JSON.stringify({ late: 0 }));
  const rows = late.map((s: any) => `<li>${esc(s.code)} — ${esc(s.stores?.name)} (${s.status === "ready" ? "جاهز ولسه ماتسلمش" : "لسه ماأكدش"}) · تسليم ${esc(s.orders.deliver_date)}</li>`).join("");
  const r = await fetch("https://api.resend.com/emails", {
    method: "POST", headers: { Authorization: `Bearer ${Deno.env.get("RESEND_API_KEY")}`, "Content-Type": "application/json" },
    body: JSON.stringify({ from: Deno.env.get("FROM_EMAIL"), to: Deno.env.get("ADMIN_EMAIL"), subject: `تنبيه: ${late.length} جزء متأخر عن الـ Hub`, html: `<div dir="rtl"><ul>${rows}</ul></div>` }),
  });
  return new Response(JSON.stringify({ late: late.length, emailed: r.ok }));
});
