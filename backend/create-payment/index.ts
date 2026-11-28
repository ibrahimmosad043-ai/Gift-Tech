// Supabase Edge Function: create-payment
// بيفتح عملية دفع في Paymob للطلب (بالمبلغ اللي في قاعدة البيانات، مش اللي جاي من المتصفح)
// ويرجّع رابط صفحة الدفع الآمنة. الأسرار بتتحط في Supabase Secrets، مش في الكود.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.45.4";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (b: unknown, s = 200) =>
  new Response(JSON.stringify(b), { status: s, headers: { ...cors, "Content-Type": "application/json" } });

const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
const SECRET_KEY = Deno.env.get("PAYMOB_SECRET_KEY")!;
const PUBLIC_KEY = Deno.env.get("PAYMOB_PUBLIC_KEY")!;
const INTEGRATION_IDS = (Deno.env.get("PAYMOB_INTEGRATION_IDS") ?? "")
  .split(",").map((s) => s.trim()).filter(Boolean).map(Number);
const SITE_URL = (Deno.env.get("SITE_URL") ?? "").replace(/\/$/, "");
const BASE = Deno.env.get("PAYMOB_BASE_URL") ?? "https://accept.paymob.com";

async function createIntention(body: unknown) {
  // الـ API بيطلب الـ Secret Key في الهيدر. بنجرب Token وبعدين Bearer حسب إعداد حسابك.
  for (const scheme of ["Token", "Bearer"]) {
    const res = await fetch(`${BASE}/v1/intention/`, {
      method: "POST",
      headers: { Authorization: `${scheme} ${SECRET_KEY}`, "Content-Type": "application/json" },
      body: JSON.stringify(body),
    });
    if (res.status !== 401 && res.status !== 403) return res;
  }
  return await fetch(`${BASE}/v1/intention/`, {
    method: "POST",
    headers: { Authorization: `Token ${SECRET_KEY}`, "Content-Type": "application/json" },
    body: JSON.stringify(body),
  });
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const { code } = await req.json();
    if (!code) return json({ error: "code required" }, 400);

    const { data: o } = await db.from("orders").select("*, order_items(*)").eq("code", code).maybeSingle();
    if (!o) return json({ error: "order not found" }, 404);
    if (o.payment_status === "paid") return json({ error: "already paid" }, 409);

    // المبالغ بالقرش (piasters). مجموع البنود لازم يساوي المبلغ الكلي.
    const items = (o.order_items ?? []).map((i: any) => ({
      name: String(i.name).slice(0, 50),
      amount: Math.round(Number(i.price) * 100),
      description: String(i.options ?? i.store_name ?? "-").slice(0, 100) || "-",
      quantity: 1,
    }));
    if (Number(o.wrap_fee) > 0) {
      items.push({ name: "Gift wrapping", amount: Math.round(Number(o.wrap_fee) * 100), description: String(o.wrap_en ?? "wrap"), quantity: 1 });
    }
    if (Number(o.delivery_fee) > 0) {
      items.push({ name: "Delivery", amount: Math.round(Number(o.delivery_fee) * 100), description: String(o.delivery_zone ?? "delivery"), quantity: 1 });
    }
    const amount = items.reduce((s: number, i: any) => s + i.amount, 0);
    if (!items.length || amount !== Math.round(Number(o.total) * 100)) return json({ error: "amount mismatch" }, 500);

    // رقم موبايل مصري بصيغة +20 (Paymob بيرفض "NA")
    const digits = String(o.client_phone ?? "").replace(/\D/g, "");
    const phone = digits.startsWith("20") ? `+${digits}` : digits.startsWith("0") ? `+2${digits}` : digits.length === 10 ? `+20${digits}` : "+201000000000";

    const [first, ...rest] = String(o.client_name).trim().split(/\s+/);
    const body = {
      amount,
      currency: "EGP",
      payment_methods: INTEGRATION_IDS,
      items,
      billing_data: {
        first_name: first || "NA",
        last_name: rest.join(" ") || "NA",
        email: o.client_email || "guest@gifttech.example",
        phone_number: phone,
        apartment: "NA", floor: "NA", building: "NA", state: "NA",
        street: String(o.address).slice(0, 100),
        city: "Cairo", country: "EG",
      },
      special_reference: o.code,
      notification_url: `${Deno.env.get("SUPABASE_URL")}/functions/v1/payment-webhook`,
      redirection_url: `${SITE_URL}/?pay=return`,
    };

    const res = await createIntention(body);
    const d = await res.json().catch(() => ({}));
    if (!res.ok || !d.client_secret) {
      console.error("paymob error", res.status, JSON.stringify(d));
      return json({ error: "gateway error" }, 502);
    }
    await db.from("orders").update({ payment_ref: String(d.intention_order_id ?? d.id ?? "") }).eq("id", o.id);
    return json({ url: `${BASE}/unifiedcheckout/?publicKey=${PUBLIC_KEY}&clientSecret=${d.client_secret}` });
  } catch (e) {
    console.error(e);
    return json({ error: "server error" }, 500);
  }
});
