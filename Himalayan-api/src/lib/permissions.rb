# The permission catalogue: every module the admin console exposes and the
# actions that can be granted on it. This is the single source of truth —
# `GET /api/permissions/catalog` serves it to the admin UI, which renders the
# checkbox matrix straight from this list, and `permit!` in routes.rb checks
# against it. Adding a module means adding one entry here plus a `permit!` on
# its route; nothing else needs to change.
module App
  module Permissions
    # Order matters — it's the order the matrix renders in.
    ACTIONS = %w[view create edit delete export].freeze

    ACTION_LABELS = {
      'view'   => 'View',
      'create' => 'Create',
      'edit'   => 'Edit',
      'delete' => 'Delete',
      'export' => 'Export'
    }.freeze

    # HTTP verb -> the action it needs, used as the default for a route.
    ACTION_FOR_METHOD = {
      'GET'    => 'view',
      'HEAD'   => 'view',
      'POST'   => 'create',
      'PUT'    => 'edit',
      'PATCH'  => 'edit',
      'DELETE' => 'delete'
    }.freeze

    CRUD    = %w[view create edit delete].freeze
    CRUD_EX = %w[view create edit delete export].freeze

    # restricted: true  -> only a full-access role (Super Admin / Admin) may use
    # the module at all, so it is never offered in the permission matrix.
    MODULES = [
      { key: 'dashboard',    label: 'Dashboard',    group: 'Overview', actions: %w[view] },
      { key: 'products',     label: 'Products',     group: 'Catalogue', actions: CRUD_EX },
      { key: 'categories',   label: 'Categories',   group: 'Catalogue', actions: CRUD },
      { key: 'collections',  label: 'Collections',  group: 'Catalogue', actions: CRUD },
      { key: 'inventory',    label: 'Inventory',    group: 'Catalogue', actions: %w[view edit export] },
      { key: 'gallery',      label: 'Gallery',      group: 'Content', actions: CRUD },
      { key: 'faqs',         label: 'FAQs',         group: 'Content', actions: CRUD },
      { key: 'blogs',        label: 'Blogs',        group: 'Content', actions: CRUD },
      { key: 'case-studies', label: 'Case Studies', group: 'Content', actions: CRUD },
      { key: 'stories',      label: 'Stories',      group: 'Content', actions: CRUD },
      { key: 'testimonials', label: 'Testimonials', group: 'Content', actions: CRUD },
      { key: 'locations',    label: 'Locations',    group: 'Content', actions: CRUD },
      { key: 'seo',          label: 'SEO',          group: 'Content', actions: CRUD },
      { key: 'leads',        label: 'Leads',        group: 'Commerce', actions: CRUD_EX },
      { key: 'orders',       label: 'Orders',       group: 'Commerce', actions: CRUD_EX },
      { key: 'customers',    label: 'Customers',    group: 'Commerce', actions: CRUD_EX },
      { key: 'users',        label: 'User Management', group: 'Administration', actions: CRUD, restricted: true },
      { key: 'roles',        label: 'Roles & Permissions', group: 'Administration', actions: CRUD, restricted: true },
      { key: 'settings',     label: 'Settings',     group: 'Administration', actions: %w[view edit], restricted: true }
    ].freeze

    MODULE_KEYS = MODULES.map { |m| m[:key] }.freeze

    RESTRICTED_KEYS = MODULES.select { |m| m[:restricted] }.map { |m| m[:key] }.freeze

    ASSIGNABLE = MODULES.reject { |m| m[:restricted] }.freeze

    def self.module_for(key)
      MODULES.find { |m| m[:key] == key.to_s }
    end

    def self.restricted?(key)
      RESTRICTED_KEYS.include?(key.to_s)
    end

    def self.valid_action?(key, action)
      mod = module_for(key)
      !mod.nil? && mod[:actions].include?(action.to_s)
    end

    # Drops anything the catalogue doesn't recognise, so a hand-crafted API call
    # can't store a permission the UI never offered (e.g. a restricted module,
    # or "delete" on a module that has no delete).
    def self.sanitize(map)
      return {} unless map.is_a?(Hash)

      map.each_with_object({}) do |(key, actions), out|
        key = key.to_s
        next if restricted?(key)

        mod = module_for(key)
        next if mod.nil?

        allowed = Array(actions).map(&:to_s).uniq.select { |a| mod[:actions].include?(a) }
        # "create/edit/delete/export without view" is meaningless in a UI where
        # you must open the module first — normalise it away.
        allowed |= ['view'] unless allowed.empty?
        out[key] = mod[:actions] & allowed unless allowed.empty?
      end
    end

    # Every module with every action it supports — what a full-access role
    # effectively holds. Sent to the admin console so the frontend can answer
    # `can?` with one uniform code path instead of special-casing Super Admin.
    def self.full_map
      MODULES.each_with_object({}) { |m, out| out[m[:key]] = m[:actions].dup }
    end

    # The action an HTTP request implies when a route doesn't name one.
    def self.action_for_method(method)
      ACTION_FOR_METHOD.fetch(method.to_s.upcase, 'view')
    end

    def self.catalog
      {
        actions: ACTIONS.map { |a| { key: a, label: ACTION_LABELS[a] } },
        modules: MODULES.map do |m|
          { key: m[:key], label: m[:label], group: m[:group],
            actions: m[:actions], restricted: !!m[:restricted] }
        end
      }
    end
  end
end
