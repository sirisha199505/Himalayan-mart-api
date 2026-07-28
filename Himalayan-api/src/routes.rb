
class App::Routes < Roda
  include App::Router::AllPlugins
  plugin :not_found do
    { status: 'error', data: 'Not Found' }
  end

  def do_crud(klass, r, only='CRUDL', opts = {})
    r.post { klass[r, opts].create } if only.include?('C')
    r.get(Integer) {|id| klass[r, opts.merge(id: id)].get} if only.include?('R')
    r.get { klass[r, opts].list } if only.include?('L')
    r.put(Integer) {|id| klass[r, opts.merge(id: id)].update } if only.include?('U')
    r.delete(Integer) {|id| klass[r, opts.merge(id: id)].delete } if only.include?('D')
  end

  # Mount an entity's REST endpoints behind the permission catalogue.
  #
  # `key` is the module key from App::Permissions and the required action is
  # derived from the HTTP verb (GET→view, POST→create, PUT→edit, DELETE→delete),
  # so a single call gates the whole of CRUD. Export is matched first and gated
  # separately because no verb implies it — it is a GET like any other read.
  def guarded_crud(key, klass, r, only: 'CRUDL')
    if App::Permissions.valid_action?(key, 'export')
      r.get('export') do
        permit!(key, 'export')
        klass[r].export_csv
      end
    end

    permit!(key)
    do_crud(klass, r, only)
  end

  route do |r|
    r.public

    r.root do
      File.read(File.join(App.root, 'public', 'index.html'))
    end

    r.on 'admin' do
      r.get do
        File.read(File.join(App.root, 'public', 'index.html'))
      end
    end

    r.on 'api' do
      r.response['Content-Type'] = 'application/json'

      # Public endpoints (no auth required)
      r.post('login') { Session[r].login }
      r.post('forgot-password') { Users[r].forgot_password }
      r.post('validate-password-token') { Users[r].validate_password_token }
      r.post('reset-password') { Users[r].reset_password }

      r.get 'version' do
        { status: 'success', version: 1 }
      end

      # Lightweight liveness probe for uptime monitors / keep-warm pings.
      # Intentionally does NOT touch the DB so a cold instance answers fast.
      r.get 'health' do
        { status: 'ok' }
      end

      # Public store settings for the storefront (whitelisted, no auth)
      r.get('store-info') { Settings[r].public_info }

      # Public guest checkout + Razorpay payment (no auth — storefront shoppers)
      r.on 'checkout' do
        r.post('create-order') { Checkout[r].create_order }
        r.post('verify')       { Checkout[r].verify }
        r.post('cod')          { Checkout[r].place_cod }
        r.get('order')         { Checkout[r].show }
        # Where HDFC SmartGateway sends the customer's browser after payment.
        # Both verbs: the bank may redirect with a GET or post the result back
        # as a form, and which one varies by merchant configuration.
        r.on('return') do
          r.get  { Checkout[r].payment_return }
          r.post { Checkout[r].payment_return }
        end
      end

      # Public storefront reads (no auth). GET-only, active-only.
      r.on 'public' do
        r.on('products') do
          r.get('slug', String) { |s| Products[r].public_get_by_slug(s) }
          r.get { Products[r].public_list }
        end
        r.on('categories') do
          r.get('slug', String) { |s| Categories[r].public_get_by_slug(s) }
          r.get { Categories[r].public_list }
        end
        r.on('blogs') do
          r.get('slug', String) { |s| Blogs[r].public_get_by_slug(s) }
          r.get { Blogs[r].public_list }
        end
        r.on('case-studies') do
          r.get('slug', String) { |s| CaseStudies[r].public_get_by_slug(s) }
          r.get { CaseStudies[r].public_list }
        end
        r.on('stories') do
          r.get('slug', String) { |s| Stories[r].public_get_by_slug(s) }
          r.get { Stories[r].public_list }
        end
        r.on('collections') do
          r.get('slug', String) { |s| Collections[r].public_get_by_slug(s) }
          r.get { Collections[r].public_list }
        end
        # No slug column — list only.
        r.on('gallery')   { r.get { GalleryItems[r].public_list } }
        r.on('faqs')      { r.get { Faqs[r].public_list } }
        r.on('locations') { r.get { Locations[r].public_list } }
        # Page titles/descriptions for the storefront's <head>. Without this the
        # SEO admin screen writes rows nothing can read — the storefront is
        # anonymous, so it can't reach the authenticated /api/seo.
        r.on('seo')       { r.get { Seos[r].public_list } }
        # Storefront enquiry submissions (Enquire Now / consultation / contact).
        r.on('leads')     { r.post { Leads[r].public_create } }
        # Testimonials: read the approved ones, or write your own (which lands
        # unapproved and waits for an admin).
        r.on 'testimonials' do
          r.get  { Testimonials[r].public_list }
          r.post { Testimonials[r].public_create }
        end
      end

      # Authentication required for all routes below
      auth_required!

      # User profile routes (any authenticated staff member). `me/info` also
      # carries the caller's effective permissions, which is how the admin
      # console learns what to render — the frontend never derives access from
      # the role id it saw at login.
      r.on 'me' do
        r.get('info') { Users[r].info }
        r.put('update-password') { Users[r].update_password }
      end

      # Everything below is the admin console. `staff_required!` is the coarse
      # gate (active account, active role, at least one grant); `permit!` inside
      # each branch is the real one, module by module and action by action.
      staff_required!

      begin
        r.on('products')      { guarded_crud('products', Products, r) }
        r.on('categories')    { guarded_crud('categories', Categories, r) }
        r.on('gallery')       { guarded_crud('gallery', GalleryItems, r) }
        r.on('faqs')          { guarded_crud('faqs', Faqs, r) }
        r.on('locations')     { guarded_crud('locations', Locations, r) }
        r.on('blogs')         { guarded_crud('blogs', Blogs, r) }
        r.on('case-studies')  { guarded_crud('case-studies', CaseStudies, r) }
        r.on('stories')       { guarded_crud('stories', Stories, r) }
        r.on('testimonials')  { guarded_crud('testimonials', Testimonials, r) }
        r.on('collections')   { guarded_crud('collections', Collections, r) }
        r.on 'seo' do
          r.get('pages') { permit!('seo', 'view'); Seos[r].pages }
          guarded_crud('seo', Seos, r)
        end
        r.on('leads')         { guarded_crud('leads', Leads, r) }
        r.on('orders')        { guarded_crud('orders', Orders, r) }
        r.on('customers')     { guarded_crud('customers', Customers, r) }

        # Stock lives on products, but "may edit stock" and "may edit the
        # catalogue" are different jobs (a Warehouse Manager has the first and
        # not the second). Its own endpoints make the `inventory` permission
        # real and confine writes to the stock fields.
        r.on 'inventory' do
          r.get('export') { permit!('inventory', 'export'); Inventory[r].export_csv }
          permit!('inventory')
          r.get { Inventory[r].list }
          r.put(Integer) { |id| Inventory[r, id: id].update }
        end

        r.get('analytics') do
          permit!('dashboard', 'view')
          Analytics[r].summary
        end

        # --- Administration: restricted modules, so `permit!` admits only a
        # full-access role (Super Admin / Admin). No permission map can grant
        # these, which is what keeps user management from being self-serve.
        r.on 'users' do
          guarded_crud('users', Users, r)
        end

        r.on 'roles' do
          r.get('catalog') { permit!('roles', 'view'); Roles[r].catalog }
          guarded_crud('roles', Roles, r)
        end

        r.on 'settings' do
          permit!('settings')
          r.get { Settings[r].current }
          r.put { Settings[r].save_current }
        end
      rescue => e
        App.logger.error("API Error: #{e.message}")
        App.logger.error(e.backtrace)
        r.response.status = 400
        { status: 'error', message: "An error occurred: #{e.message}" }
      end
    end

    # Fallback route
    r.get do
      File.read(File.join(App.root, 'public', 'index.html'))
    end
  end

  before do
    @time = Time.now
    App::Helpers::Before.run!(request)
  end

  after do |res|
    rtype = request.request_method
    App.logger.info("→ [#{Time.now - @time} seconds] - [#{rtype}]#{request.path}")
  end

  def auth_required!
    unless App.cu.valid?
      request.halt(401, {'Content-Type' => 'application/json'},{ status: 'Unauthorized!' }.to_json)
    end
  end

  def forbidden!(message)
    request.halt(
      403,
      { 'Content-Type' => 'application/json' },
      { status: 'error', data: message }.to_json
    )
  end

  # Coarse gate: an active account, holding an active role, that grants at least
  # something. A user who has been deactivated never gets this far — CurrentUser
  # only loads active accounts, so their existing token 401s on the next request.
  def staff_required!
    unless App.cu.user_obj&.staff?
      forbidden!('Your account has no admin access. Please contact an administrator.')
    end
  end

  # The real gate. `mod` is a module key from the permission catalogue; `action`
  # defaults to whatever the HTTP verb implies. Restricted modules (users, roles,
  # settings) are reachable only by a full-access role — see User#can?.
  def permit!(mod, action = nil)
    action ||= App::Permissions.action_for_method(request.request_method)
    return if App.cu.user_obj&.can?(mod, action)

    label = App::Permissions.module_for(mod)&.dig(:label) || mod
    App.logger.warn(
      "Forbidden: user #{App.cu.id.inspect} tried to #{action} #{mod} " \
      "(#{request.request_method} #{request.path})"
    )
    forbidden!("You don't have permission to #{action} #{label}.")
  end

  # Super Admin only. Nothing routes through this any more — Super Admin and
  # Admin are deliberately identical — but it stays available for a future rule
  # that genuinely must separate the two.
  def super_admin_required!
    unless App.cu.user_obj&.super_admin?
      forbidden!('Super Admin access required.')
    end
  end
end

App.require_blob('services/base.rb')
App.require_blob('services/*.rb')

App::Routes.send(:include, App::Services)
