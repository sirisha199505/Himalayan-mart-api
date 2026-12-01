# AI-chat transcripts.
#
# `record` is called by the storefront's chat server (Next.js /api/chat) after
# every reply, authenticated with the shared CHAT_LOG_KEY — never by a browser.
# Staff read and delete transcripts through the `chats` permission module.
class App::Services::ChatLogs < App::Services::Base
  SESSION_RE   = /\A[A-Za-z0-9_-]{8,64}\z/
  MAX_MESSAGES = 80
  MAX_CHARS    = 4000

  def model; ChatConversation; end

  def list
    ds = model.order(Sequel.desc(:updated_at)).limit(500)
    if qs[:search].present?
      term = "%#{qs[:search]}%"
      ds = ds.where(Sequel.ilike(:first_message, term) | Sequel.ilike(:customer_name, term))
    end
    ds = ds.where(handoff: true) if qs[:handoff].to_s == 'true'
    return_success(ds.all.map(&:to_pos))
  end

  def export_ds
    model.order(Sequel.desc(:updated_at))
  end

  # POST /api/chat-log
  def record
    key = ENV['CHAT_LOG_KEY'].to_s
    given = request.env['HTTP_X_CHAT_KEY'].to_s
    # Unconfigured, or the wrong key: look like there's nothing here.
    return_errors!('Not Found', 404) if key.empty? || !Rack::Utils.secure_compare(key, given)

    session_id = params&.dig(:session_id).to_s
    return_errors!({ session_id: 'is invalid' }, 400) unless session_id.match?(SESSION_RE)

    messages = clean_messages(params[:messages])
    return_errors!({ messages: "can't be blank" }, 400) if messages.empty?

    convo = model.first(session_id: session_id) || model.new(session_id: session_id)
    customer = App::CustomerAuth.customer_for(params[:customer_token])
    if customer
      convo.customer_id = customer.id
      convo.customer_name = customer.name
    end
    convo.messages = Sequel.pg_jsonb(messages)
    convo.message_count = messages.length
    convo.first_message ||= messages.find { |m| m['role'] == 'user' }&.dig('content').to_s[0, 300]
    convo.handoff = true if params[:handoff] == true || params[:handoff].to_s == 'true'
    convo.updated_at = Time.now

    save(convo) { return_success(saved: true) }
  end

  private

  # Plain role/content pairs plus what the chat showed (product slugs, order
  # codes), trimmed so a client can't store an unbounded blob.
  def clean_messages(raw)
    return [] unless raw.is_a?(Array)

    raw.last(MAX_MESSAGES).filter_map do |m|
      next unless m.is_a?(Hash)

      role = m['role'].to_s
      next unless %w[user assistant].include?(role)

      row = { 'role' => role, 'content' => m['content'].to_s[0, MAX_CHARS] }
      products = Array(m['products']).map(&:to_s).grep(/\A[a-z0-9-]{1,120}\z/).first(12)
      orders = Array(m['orders']).map(&:to_s).grep(/\A[A-Z0-9-]{1,40}\z/).first(12)
      row['products'] = products if products.any?
      row['orders'] = orders if orders.any?
      next if row['content'].strip.empty? && products.empty? && orders.empty?

      row
    end
  end
end
