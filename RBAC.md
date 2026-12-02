# Role-Based Access Control

Access is decided by one question, asked in one place: **may this user perform
this _action_ on this _module_?**

- `module` — an area of the admin console: `products`, `orders`, `settings`, …
- `action` — one of `view`, `create`, `edit`, `delete`, `export`.

The catalogue of modules and the actions each supports lives in
[`src/lib/permissions.rb`](src/lib/permissions.rb). It is the single source of
truth: the API validates against it, and the admin console renders its checkbox
grid straight from it via `GET /api/roles/catalog`.

## Roles

Roles are database rows (`roles`), not code. Eight ship seeded by migration
`0008_create_roles.rb`:

| id | slug | notes |
|----|------|-------|
| 1 | `super_admin` | full access |
| 2 | `admin` | full access — **identical to Super Admin** |
| 3 | `product_manager` | catalogue |
| 4 | `store_manager` | day-to-day trading |
| 5 | `warehouse_manager` | stock + fulfilment |
| 6 | `sales_executive` | enquiries → orders |
| 7 | `accounts_manager` | revenue + reporting |
| 8 | `delivery_manager` | dispatch |

All eight are marked `system: true`: they can be renamed and re-permissioned but
never deleted, so the console can't be locked out by removing the role that owns
it. Roles 3–8 are ordinary permission maps — change them freely on **Admin →
Roles & Permissions**, or add your own roles there.

### Full access

`roles.full_access` means *every module, every action, always* — including the
three **restricted** modules (`users`, `roles`, `settings`). Only Super Admin
and Admin have it, and the API will not grant it to a role created through the
console: full access is what makes user management reachable, so letting it be
handed out would turn "configure permissions" into "mint another Super Admin".

Restricted modules never appear in the permission grid for the same reason.

### Per-user overrides

`users.permissions` (jsonb, nullable) overrides the role's map for one account.
`NULL` — the normal case — means "follow the role", so re-permissioning a role
reaches everyone holding it. Set one from the Custom permissions section of the
user form.

## Enforcement

**Backend — the real gate.** Every admin route calls `permit!` (see
`src/routes.rb`), which derives the action from the HTTP verb (`GET`→view,
`POST`→create, `PUT`→edit, `DELETE`→delete) and answers **403** if
`User#can?` says no. `guarded_crud` wires a whole entity up in one line.

**Frontend — presentation only.** The console hides menus, pages and buttons the
user can't use, driven by the permission map from `GET /api/me/info`. It is a
cache for rendering; tampering with it reveals empty screens that immediately
403, not data. The map is refreshed on every admin navigation, so a role change
lands on the user's next page view rather than at their next sign-in.

Deactivating a user (`users.active = false`) takes effect immediately: their
existing token 401s on the next request, because `CurrentUser` only loads active
accounts.

## Adding a module

1. Add an entry to `MODULES` in `src/lib/permissions.rb`.
2. Guard its route: `r.on('widgets') { guarded_crud('widgets', Widgets, r) }`.
3. Add it to `NAV` in `src/components/admin/admin-shell.jsx` (frontend), and to
   `ENTITY_MODULE` in `src/lib/api.js` if it has an EntityManager screen.

The permission grid picks it up automatically — no frontend change needed for
the grid itself.

## Export

`Export` is a real grant, not a client-side button: modules that declare it get
a `GET /api/<module>/export` endpoint (`Base#export_csv`) gated on the `export`
action. Credentials, session tokens and permission blobs are stripped from every
export (`Base::EXPORT_BLOCKLIST`).

## Inventory

Stock lives on `products`, but adjusting stock and editing the catalogue are
different jobs, so `inventory` has its own endpoints
(`src/services/inventory.rb`). They serve a narrowed product row and accept only
`stock` / `in_stock`, which is what lets a Warehouse Manager update stock without
being able to reprice the catalogue.

## Lockout guards

Independent of roles, `Services::Users` refuses to:

- deactivate, delete, or change the role on **your own** account, and
- remove the **last active full-access user**.

## Seeding a user

```
ruby scripts/seed_admin.rb "Name" email@example.com password warehouse_manager
```

The role argument takes an id or a slug; run with an unknown one to list them.
