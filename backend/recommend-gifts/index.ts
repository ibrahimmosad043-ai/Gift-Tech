// Supabase Edge Function: recommend-gifts
// بيرشّح هدايا بـ Claude. المفتاح (ANTHROPIC_API_KEY) في Supabase Secrets بس، مش في الموقع.
// الكتالوج وبيانات العميل بتتجاب من قاعدة البيانات هنا، مش من المتصفح.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.45.4";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (b: unknown, s = 200) =>
  new Response(JSON.stringify(b), { status: s, headers: { ...cors, "Content-Type": "application/json" } });

const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
const KEY = Deno.env.get("ANTHROPIC_API_KEY")!;
const MODEL = Deno.env.get("CLAUDE_MODEL") ?? "claude-sonnet-5-5";

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const jwt = (req.headers.get("Authorization") ?? "").replace("Bearer ", "");
    const { data: { user } } = await db.auth.getUser(jwt);
    if (!user) return json({ error: "login required" }, 401);

    // حد يومي لكل عميل (5 ترشيحات) عشان محدش يستهلك رصيد Anthropic
    const DAILY_LIMIT = Number(Deno.env.get("AI_DAILY_LIMIT") ?? "5");
    const { data: allowed, error: qerr } = await db.rpc("take_ai_quota", { p_user: user.id, p_limit: DAILY_LIMIT });
    if (qerr) { console.error("quota error", qerr); return json({ error: "server error" }, 500); }
    if (!allowed) return json({ error: "daily limit reached", limit: DAILY_LIMIT }, 429);

    const a = await req.json(); // { who, occasion, budget, style, likes, types }
    const max = Number(a.budget) > 0 ? Number(a.budget) : 1e9;

    const { data: prof } = await db.from("profiles")
      .select("gender, dob, marital_status, city").eq("id", user.id).maybeSingle();
    const age = prof?.dob ? Math.floor((Date.now() - new Date(prof.dob).getTime()) / 315576e5) : null;

    const { data: rows, error } = await db.from("products")
      .select("id, name, price, collection, categories(name_ar), stores!inner(name, status)")
      .eq("available", true).eq("stores.status", "on").lte("price", max).limit(80);
    if (error) return json({ error: "catalog error" }, 500);

    const catalog = (rows ?? []).map((p: any) => ({
      id: p.id, name: p.name, price: p.price, section: p.collection ?? "",
      category: p.categories?.name_ar ?? "", store: p.stores?.name ?? "",
    }));
    if (!catalog.length) return json({ picks: [] });

    const prompt =
      `أنت مستشار هدايا في مصر. اختار 6 منتجات من الكتالوج ده بس (استخدم id بالظبط)، متنوعة بين المتاجر والأقسام وفي حدود الميزانية. ` +
      `اكتب لكل منتج سبب قصير بالعامية المصرية، وخاطب العميل بصيغة المذكر أو المؤنث حسب نوعه (gender)، وراعي نوع المستلم (recipient_gender)، ولو فيه occasion_custom يبقى دي مناسبة كتبها العميل بنفسه: اربطها بأقرب مناسبة معروفة (nearest_registered_occasion: bd ميلاد، an خطوبة/جواز، val فالنتاين، grad تخرج، promo ترقية، job وظيفة جديدة، succ نجاح، eid عيد، none مفاجأة) واختار الهدايا على أساس معنى المناسبة اللي كتبها في اختيار المنتجات، واختار هدايا غير نمطية (مش ورد وشوكولاتة بس). رد بـ JSON بس بالشكل {"picks":[{"id":"...","why":"..."}]} من غير أي كلام تاني.\n` +
      `العميل: ${JSON.stringify({ gender: prof?.gender, age, status: prof?.marital_status, city: prof?.city })}\n` +
      `الهدية: ${JSON.stringify({ who: a.who, recipient_gender: a.to_gender === "m" ? "ذكر" : a.to_gender === "f" ? "أنثى" : "غير محدد", occasion: a.occasion, occasion_custom: String(a.occasion_custom ?? "").slice(0, 80), wanted_other_type: String(a.pref_other ?? "").slice(0, 80), nearest_registered_occasion: a.occasion_near, budget: a.budget, style: a.style, likes: a.likes, types: a.types })}\n` +
      `الكتالوج: ${JSON.stringify(catalog)}`;

    const res = await fetch("https://api.anthropic.com/v1/messages", {
      method: "POST",
      headers: { "x-api-key": KEY, "anthropic-version": "2023-06-01", "content-type": "application/json" },
      body: JSON.stringify({ model: MODEL, max_tokens: 1000, messages: [{ role: "user", content: prompt }] }),
    });
    if (!res.ok) { console.error("claude error", res.status, await res.text()); return json({ error: "claude error" }, 502); }

    const text: string = (await res.json()).content?.[0]?.text ?? "";
    const m = text.match(/\{[\s\S]*\}/);
    const ids = new Set(catalog.map((c: any) => c.id));
    const picks = (m ? JSON.parse(m[0]).picks ?? [] : [])
      .filter((k: any) => ids.has(k.id)).map((k: any) => ({ id: k.id, why: String(k.why ?? "").slice(0, 200) }));
    return json({ picks });
  } catch (e) {
    console.error(e);
    return json({ error: "server error" }, 500);
  }
});
