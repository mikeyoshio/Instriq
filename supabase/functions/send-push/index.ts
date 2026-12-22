// Edge Function: send-push
//
// Disparada por un Database Webhook de Supabase configurado a mano por el
// usuario en el dashboard (Database -> Webhooks) sobre INSERT en la tabla
// `audit_log` (ver supabase/schema_v12_push_notifications.sql para el
// razonamiento completo de por que se reusa audit_log como disparador en
// vez de crear un mecanismo paralelo).
//
// Payload esperado (formato estandar de un Database Webhook de Supabase):
//   { type: 'INSERT', table: 'audit_log', schema: 'public',
//     record: { ...fila nueva de audit_log... }, old_record: null }
//
// Variables de entorno usadas:
//   - SUPABASE_URL                (ya disponible por defecto)
//   - SUPABASE_SERVICE_ROLE_KEY   (ya disponible por defecto)
//   - FCM_SERVICE_ACCOUNT_JSON    (secret que debe anadir el usuario en
//                                  Edge Functions -> Secrets: el JSON
//                                  completo del service account de Firebase
//                                  del proyecto instriq-53015. Nunca se
//                                  escribe ese valor en este archivo.)
//   - WEBHOOK_SHARED_SECRET       (secret compartido con el trigger
//                                  `trigger_send_push()` -- ver
//                                  schema_v43_security_hardening.sql. Sin
//                                  esto, cualquiera con la anon key publica
//                                  podia llamar a este endpoint directamente
//                                  con un payload fabricado e inyectar
//                                  contenido en una notificacion push real.)

import { createClient, type SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2";
import { SignJWT, importPKCS8 } from "https://esm.sh/jose@5";

const FCM_PROJECT_ID = "instriq-53015";
const FCM_SEND_URL = `https://fcm.googleapis.com/v1/projects/${FCM_PROJECT_ID}/messages:send`;
const FCM_SCOPE = "https://www.googleapis.com/auth/firebase.messaging";
const TOKEN_URL = "https://oauth2.googleapis.com/token";

interface AuditLogRecord {
  id: string;
  organization_id: string | null;
  actor_id: string | null;
  action: string;
  entity_type: string | null;
  entity_id: string | null;
  workspace_id: string | null;
  metadata: Record<string, unknown> | null;
  created_at: string;
}

interface WebhookPayload {
  type: string;
  table: string;
  schema: string;
  record: AuditLogRecord;
  old_record: AuditLogRecord | null;
}

interface ServiceAccount {
  client_email: string;
  private_key: string;
  [key: string]: unknown;
}

interface NotificationPlan {
  title: string;
  body: string;
  recipientUserIds: string[];
}

// EPIC "versionat d'instrumental personalitzat" (docs/ADR_004_VERSIONING.md
// §5): custom_instrument_versions sigue exactamente el mismo ciclo de
// submit/approve/reject que group_document_versions, así que se generalizan
// las 3 acciones en vez de duplicar resolveNotificationPlan para una 4a
// entidad — trays/preference_cards/esterilización no están aquí a propósito
// (decisión ya tomada, ver ADR-004 §7: sin push para esas 3).
const SUBMITTED_ACTIONS = new Set(["document_version_submitted", "custom_instrument_version_submitted"]);
const APPROVED_ACTIONS = new Set(["document_version_approved", "custom_instrument_version_approved"]);
const REJECTED_ACTIONS = new Set(["document_version_rejected", "custom_instrument_version_rejected"]);

// Notificacion activa de seguimiento (schema_v59_content_follows.sql): push
// opt-in a quien sigue un contenido, cuando se publica una version nueva
// (= accion "aprobado"). A proposito SEPARADO de APPROVED_ACTIONS de arriba
// -- incluir aqui tray/preference_card NO reabre la decision de ADR-004 SS7
// ("sin push de autor para esas 3"): esa decision era sobre notificar al
// autor por defecto en cada transaccion, esto es opt-in y solo a quien
// decidio seguir ese contenido en concreto.
const FOLLOW_TABLE_BY_ACTION: Record<string, { table: string; parentColumn: string; followRefType: string }> = {
  document_version_approved: {
    table: "group_document_versions",
    parentColumn: "document_id",
    followRefType: "group_document",
  },
  tray_version_approved: { table: "tray_versions", parentColumn: "tray_id", followRefType: "tray" },
  preference_card_version_approved: {
    table: "preference_card_versions",
    parentColumn: "card_id",
    followRefType: "preference_card",
  },
  custom_instrument_version_approved: {
    table: "custom_instrument_versions",
    parentColumn: "custom_instrument_id",
    followRefType: "custom",
  },
};

// "Llegit i entès" (schema_v77): avisa les persones a qui s'assigna una
// lectura (directament o pels seus equips) o un pla d'acollida.
const READING_ACTIONS = new Set(["reading_assigned", "onboarding_plan_assigned"]);

const RELEVANT_ACTIONS = new Set([
  ...READING_ACTIONS,
  ...SUBMITTED_ACTIONS,
  ...APPROVED_ACTIONS,
  ...REJECTED_ACTIONS,
  ...Object.keys(FOLLOW_TABLE_BY_ACTION),
]);

Deno.serve(async (req: Request) => {
  try {
    const expectedSecret = Deno.env.get("WEBHOOK_SHARED_SECRET");
    const providedSecret = req.headers.get("x-webhook-secret");
    if (!expectedSecret || providedSecret !== expectedSecret) {
      return jsonResponse({ ok: false, error: "unauthorized" }, 401);
    }

    const payload = (await req.json()) as WebhookPayload;
    const record = payload?.record;

    if (!record || !RELEVANT_ACTIONS.has(record.action)) {
      return jsonResponse({ ok: true, skipped: true, reason: "action no relevante" });
    }

    const supabaseUrl = Deno.env.get("SUPABASE_URL");
    const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    if (!supabaseUrl || !serviceRoleKey) {
      return jsonResponse({ ok: false, error: "faltan SUPABASE_URL/SUPABASE_SERVICE_ROLE_KEY" }, 200);
    }

    const admin = createClient(supabaseUrl, serviceRoleKey, {
      auth: { persistSession: false },
    });

    const plan = await resolveNotificationPlan(admin, record);
    const followPlan = await resolveFollowerPlan(admin, record);

    const recipientIds = new Set<string>(plan?.recipientUserIds ?? []);
    for (const id of followPlan?.recipientUserIds ?? []) recipientIds.add(id);

    const title = plan?.title ?? followPlan?.title;
    const body = plan?.body ?? followPlan?.body;

    if (!title || !body || recipientIds.size === 0) {
      return jsonResponse({ ok: true, skipped: true, reason: "sin destinatarios" });
    }

    // Solo a personas que hoy pertenecen al centro del evento: el resto de
    // esta funcion usa service role y no pasa por RLS (schema_v78).
    const { data: orgProfiles } = record.organization_id
      ? await admin
        .from("profiles")
        .select("id")
        .eq("organization_id", record.organization_id)
        .in("id", Array.from(recipientIds))
      : { data: [] };
    const allowedIds = (orgProfiles ?? []).map((row) => row.id as string);
    if (allowedIds.length === 0) {
      return jsonResponse({ ok: true, skipped: true, reason: "sin destinatarios en el centro" });
    }

    const { data: tokenRows, error: tokenError } = await admin
      .from("device_tokens")
      .select("id, fcm_token, user_id")
      .in("user_id", allowedIds);

    if (tokenError) {
      return jsonResponse({ ok: false, error: `error leyendo device_tokens: ${tokenError.message}` }, 200);
    }

    if (!tokenRows || tokenRows.length === 0) {
      return jsonResponse({ ok: true, skipped: true, reason: "destinatarios sin device_tokens" });
    }

    const serviceAccountJson = Deno.env.get("FCM_SERVICE_ACCOUNT_JSON");
    if (!serviceAccountJson) {
      return jsonResponse({ ok: false, error: "falta el secret FCM_SERVICE_ACCOUNT_JSON" }, 200);
    }
    const serviceAccount = JSON.parse(serviceAccountJson) as ServiceAccount;
    const accessToken = await getFcmAccessToken(serviceAccount);

    const data: Record<string, string> = {
      entity_type: record.entity_type ?? "",
      entity_id: record.entity_id ?? "",
      workspace_id: record.workspace_id ?? "",
    };

    let sent = 0;
    let failed = 0;
    const deadTokenIds: string[] = [];

    for (const row of tokenRows) {
      const result = await sendFcmMessage(accessToken, row.fcm_token, title, body, data);
      if (result.ok) {
        sent += 1;
      } else {
        failed += 1;
        if (result.deadToken) {
          deadTokenIds.push(row.id as string);
        }
      }
    }

    if (deadTokenIds.length > 0) {
      await admin.from("device_tokens").delete().in("id", deadTokenIds);
    }

    return jsonResponse({
      ok: true,
      action: record.action,
      recipients: allowedIds.length,
      tokens_total: tokenRows.length,
      sent,
      failed,
      tokens_cleaned: deadTokenIds.length,
    });
  } catch (error) {
    // Nunca devolvemos un status de error: un Database Webhook reintenta
    // indefinidamente ante un fallo no 2xx, y esto no es una operacion
    // critica que merezca reintentos infinitos.
    return jsonResponse({ ok: false, error: String(error) }, 200);
  }
});

async function resolveNotificationPlan(
  admin: SupabaseClient,
  record: AuditLogRecord,
): Promise<NotificationPlan | null> {
  const metadataTitle =
    typeof record.metadata?.title === "string" ? (record.metadata!.title as string) : undefined;

  if (READING_ACTIONS.has(record.action)) {
    const ids = (key: string): string[] =>
      Array.isArray(record.metadata?.[key]) ? (record.metadata![key] as unknown[]).map(String) : [];
    const recipientIds = new Set<string>(ids("user_ids"));
    const teamIds = ids("team_ids");
    if (teamIds.length > 0) {
      const { data: members } = await admin.from("team_members").select("user_id").in("team_id", teamIds);
      for (const row of members ?? []) recipientIds.add(row.user_id as string);
    }
    if (record.actor_id) recipientIds.delete(record.actor_id);
    const isPlan = record.action === "onboarding_plan_assigned";
    const name = typeof record.metadata?.name === "string" ? (record.metadata!.name as string) : undefined;
    return {
      title: isPlan ? "Tienes un plan de acogida" : "Tienes algo nuevo que leer",
      body: (isPlan ? name : metadataTitle) ?? "Lo encontrarás en Hoy, en Pendiente de leer.",
      recipientUserIds: Array.from(recipientIds),
    };
  }

  if (SUBMITTED_ACTIONS.has(record.action)) {
    if (!record.workspace_id) return null;

    const recipientIds = new Set<string>();

    const { data: approvers } = await admin
      .from("workspace_members")
      .select("user_id")
      .eq("workspace_id", record.workspace_id)
      .eq("role", "approver");
    for (const row of approvers ?? []) {
      recipientIds.add(row.user_id as string);
    }

    if (record.organization_id) {
      const { data: admins } = await admin
        .from("profiles")
        .select("id")
        .eq("organization_id", record.organization_id)
        .eq("is_admin", true);
      for (const row of admins ?? []) {
        recipientIds.add(row.id as string);
      }
    }

    if (record.actor_id) {
      recipientIds.delete(record.actor_id);
    }

    return {
      title: "Nuevo contenido en revision",
      body: metadataTitle ?? "Hay una version nueva esperando tu revision.",
      recipientUserIds: Array.from(recipientIds),
    };
  }

  if (APPROVED_ACTIONS.has(record.action) || REJECTED_ACTIONS.has(record.action)) {
    if (!record.entity_id) return null;

    const versionTable = record.action.startsWith("custom_instrument")
      ? "custom_instrument_versions"
      : "group_document_versions";

    const { data: version } = await admin
      .from(versionTable)
      .select("author_id")
      .eq("id", record.entity_id)
      .maybeSingle();

    const authorId = version?.author_id as string | null | undefined;
    if (!authorId || authorId === record.actor_id) {
      return null;
    }

    const title = APPROVED_ACTIONS.has(record.action)
      ? "Tu contenido fue aprobado"
      : "Tu contenido necesita cambios";

    return {
      title,
      body: metadataTitle ?? "Revisa el estado de tu contenido.",
      recipientUserIds: [authorId],
    };
  }

  return null;
}

// Notificacion activa de seguimiento (schema_v59_content_follows.sql):
// resuelve, para una accion "aprobado" de cualquiera de los 4 tipos de
// contenido privado, quien sigue la ENTIDAD estable (no la version
// concreta) y le avisa. Deliberadamente una consulta aparte del select ya
// hecho en resolveNotificationPlan (que solo cubre 2 de las 4 tablas, para
// el autor) en vez de fusionar ambas funciones -- misma tabla consultada 2
// veces, pero mantiene cada funcion con una responsabilidad clara en una
// Edge Function de bajo trafico donde no importa esa consulta extra.
async function resolveFollowerPlan(
  admin: SupabaseClient,
  record: AuditLogRecord,
): Promise<NotificationPlan | null> {
  const config = FOLLOW_TABLE_BY_ACTION[record.action];
  if (!config || !record.entity_id) return null;

  const { data: versionRow } = await admin
    .from(config.table)
    .select(config.parentColumn)
    .eq("id", record.entity_id)
    .maybeSingle();

  const parentId = versionRow?.[config.parentColumn] as string | undefined;
  if (!parentId) return null;

  const { data: followRows } = await admin
    .from("content_follows")
    .select("user_id")
    .eq("ref_type", config.followRefType)
    .eq("ref_id", parentId);

  const recipientUserIds = (followRows ?? [])
    .map((row) => row.user_id as string)
    .filter((uid) => uid !== record.actor_id);

  if (recipientUserIds.length === 0) return null;

  const metadataTitle =
    typeof record.metadata?.title === "string" ? (record.metadata!.title as string) : undefined;

  return {
    title: "Contenido que sigues se ha actualizado",
    body: metadataTitle ?? "Hay una version nueva publicada.",
    recipientUserIds,
  };
}

async function getFcmAccessToken(serviceAccount: ServiceAccount): Promise<string> {
  const privateKey = await importPKCS8(serviceAccount.private_key, "RS256");

  const assertion = await new SignJWT({ scope: FCM_SCOPE })
    .setProtectedHeader({ alg: "RS256", typ: "JWT" })
    .setIssuer(serviceAccount.client_email)
    .setAudience(TOKEN_URL)
    .setIssuedAt()
    .setExpirationTime("1h")
    .sign(privateKey);

  const response = await fetch(TOKEN_URL, {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion,
    }),
  });

  if (!response.ok) {
    const text = await response.text();
    throw new Error(`No se pudo obtener el access token de FCM: ${response.status} ${text}`);
  }

  const body = (await response.json()) as { access_token: string };
  return body.access_token;
}

async function sendFcmMessage(
  accessToken: string,
  fcmToken: string,
  title: string,
  body: string,
  data: Record<string, string>,
): Promise<{ ok: boolean; deadToken?: boolean }> {
  const response = await fetch(FCM_SEND_URL, {
    method: "POST",
    headers: {
      Authorization: `Bearer ${accessToken}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify({
      message: {
        token: fcmToken,
        notification: { title, body },
        data,
      },
    }),
  });

  if (response.ok) {
    return { ok: true };
  }

  const errorBody = await response.json().catch(() => null) as
    | { error?: { status?: string; details?: Array<{ errorCode?: string }> } }
    | null;

  const status = errorBody?.error?.status;
  const errorCode = errorBody?.error?.details?.[0]?.errorCode;
  const deadToken = status === "NOT_FOUND" || status === "UNREGISTERED" || errorCode === "UNREGISTERED";

  return { ok: false, deadToken };
}

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}
