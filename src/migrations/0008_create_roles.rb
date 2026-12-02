require 'json'

# Role-Based Access Control.
#
# `users.role` already held an integer (1 = Super Admin, 2 = Admin), so this
# migration turns that column into a reference to a real `roles` row by seeding
# Super Admin as id 1 and Admin as id 2 — existing accounts keep working with no
# data change. Everything else about a role (its label, whether it has full
# access, and its module-wise permissions) now lives in the database, so new
# roles and permissions are configuration, not a code change.
#
# `permissions` is a jsonb map of module key -> array of allowed actions, e.g.
#   { "products": ["view","create","edit"], "orders": ["view","export"] }
# A role with full_access = true ignores the map and is allowed everything; that
# flag is reserved for Super Admin and Admin, which are deliberately identical.
Sequel.migration do
  up do
    create_table(:roles) do
      primary_key :id
      String   :slug, null: false, unique: true
      String   :name, null: false
      String   :description, text: true
      # Super Admin / Admin — every module, every action, always.
      TrueClass :full_access, default: false
      # Built-in roles: they can be re-permissioned but never deleted, so the
      # console can't be locked out by removing the role that owns it.
      TrueClass :system, default: false
      column   :permissions, :jsonb, default: '{}'
      TrueClass :active, default: true
      Integer  :created_by
      Integer  :updated_by
      DateTime :created_at, default: Sequel::CURRENT_TIMESTAMP
      DateTime :updated_at, default: Sequel::CURRENT_TIMESTAMP
      index :slug
    end

    crud       = %w[view create edit delete]
    crud_ex    = %w[view create edit delete export]
    view_only  = %w[view]

    roles = [
      { id: 1, slug: 'super_admin', name: 'Super Admin', full_access: true, system: true,
        description: 'Unrestricted access to every module, setting and report.',
        permissions: {} },
      { id: 2, slug: 'admin', name: 'Admin', full_access: true, system: true,
        description: 'Identical to Super Admin — full access to every module, setting and report.',
        permissions: {} },
      { id: 3, slug: 'product_manager', name: 'Product Manager', system: true,
        description: 'Owns the catalogue: products, categories, collections and imagery.',
        permissions: {
          'dashboard' => view_only, 'products' => crud_ex, 'categories' => crud,
          'collections' => crud, 'gallery' => crud, 'inventory' => %w[view edit export],
          'seo' => %w[view edit]
        } },
      { id: 4, slug: 'store_manager', name: 'Store Manager', system: true,
        description: 'Runs day-to-day trading: orders, customers, leads and stock.',
        permissions: {
          'dashboard' => view_only, 'products' => %w[view edit], 'inventory' => %w[view edit export],
          'orders' => crud_ex, 'customers' => %w[view create edit export],
          'leads' => crud_ex, 'locations' => view_only
        } },
      { id: 5, slug: 'warehouse_manager', name: 'Warehouse Manager', system: true,
        description: 'Stock levels and order fulfilment.',
        permissions: {
          'dashboard' => view_only, 'products' => view_only,
          'inventory' => %w[view edit export], 'orders' => %w[view edit],
          'locations' => view_only
        } },
      { id: 6, slug: 'sales_executive', name: 'Sales Executive', system: true,
        description: 'Works enquiries through to orders.',
        permissions: {
          'dashboard' => view_only, 'products' => view_only, 'leads' => crud_ex,
          'customers' => %w[view create edit], 'orders' => %w[view create edit]
        } },
      { id: 7, slug: 'accounts_manager', name: 'Accounts Manager', system: true,
        description: 'Revenue, invoicing and reporting.',
        permissions: {
          'dashboard' => view_only, 'orders' => %w[view edit export],
          'customers' => %w[view export], 'leads' => %w[view export],
          'products' => view_only
        } },
      { id: 8, slug: 'delivery_manager', name: 'Delivery Manager', system: true,
        description: 'Dispatch and delivery status.',
        permissions: {
          'dashboard' => view_only, 'orders' => %w[view edit export],
          'customers' => view_only, 'locations' => %w[view edit]
        } }
    ]

    roles.each do |role|
      self[:roles].insert(role.merge(permissions: JSON.generate(role[:permissions])))
    end

    # Explicit ids above leave the sequence at 0, so the next role created from
    # the admin console would collide with id 1.
    run "SELECT setval('roles_id_seq', (SELECT MAX(id) FROM roles))"

    alter_table(:users) do
      # Per-user override of the role's permission map. NULL (the default and
      # the normal case) means "inherit whatever the role grants", so
      # re-permissioning a role still reaches every user who holds it. A value
      # here is a deliberate exception for one account.
      add_column :permissions, :jsonb

      # users.role has always held a role id; now that ids are real rows, let
      # the database say so. This also stops a role being deleted while staff
      # still hold it, independently of the check in the roles service.
      add_foreign_key [:role], :roles, name: :users_role_fkey
    end
  end

  down do
    alter_table(:users) do
      drop_foreign_key [:role], name: :users_role_fkey
      drop_column :permissions
    end
    drop_table(:roles)
  end
end
