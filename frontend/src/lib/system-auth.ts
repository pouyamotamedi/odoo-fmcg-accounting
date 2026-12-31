import { NextResponse } from 'next/server';

/**
 * Server-side guard for /api/system/* routes (backup, restore, update).
 * Verifies the caller's Odoo session cookie against the internal Odoo
 * instance and requires an admin-level group (same groups the login flow
 * treats as admin). Returns a NextResponse to send back when unauthorized,
 * or null when the caller is an authenticated admin.
 */

const ADMIN_GROUPS = [
  'Administration / Settings',
  'Administration / Access Rights',
  'Accounting / Billing',
  'Accounting / Accountant',
];

async function odooJsonRpc(path: string, params: unknown, cookie: string) {
  const base = process.env.ODOO_INTERNAL_URL || 'http://localhost:8071';
  const response = await fetch(`${base}${path}`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Cookie: cookie },
    body: JSON.stringify({ jsonrpc: '2.0', id: Date.now(), method: 'call', params }),
    cache: 'no-store',
  });
  const data = await response.json().catch(() => null);
  if (!response.ok || !data || data.error) {
    throw new Error('Odoo session check failed');
  }
  return data.result;
}

export async function requireAdminSession(request: Request): Promise<NextResponse | null> {
  const unauthorized = () =>
    NextResponse.json(
      { success: false, error: 'دسترسی غیرمجاز؛ ابتدا وارد حساب مدیر شوید' },
      { status: 401 },
    );

  try {
    const cookie = request.headers.get('cookie') || '';
    if (!/(?:^|;\s*)session_id=/.test(cookie)) return unauthorized();

    const session = await odooJsonRpc('/web/session/get_session_info', {}, cookie);
    const uid = session?.uid;
    if (!uid) return unauthorized();

    const users = await odooJsonRpc(
      '/web/dataset/call_kw',
      {
        model: 'res.users',
        method: 'read',
        args: [[uid]],
        kwargs: { fields: ['groups_id'] },
      },
      cookie,
    );
    const groupIds: number[] = users?.[0]?.groups_id || [];
    if (groupIds.length === 0) return unauthorized();

    const groups = await odooJsonRpc(
      '/web/dataset/call_kw',
      {
        model: 'res.groups',
        method: 'search_read',
        args: [[['id', 'in', groupIds], ['full_name', 'in', ADMIN_GROUPS]]],
        kwargs: { fields: ['id'], limit: 1 },
      },
      cookie,
    );
    if (!groups || groups.length === 0) return unauthorized();

    return null;
  } catch {
    return unauthorized();
  }
}
