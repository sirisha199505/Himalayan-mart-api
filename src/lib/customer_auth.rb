# Shopper (storefront) sessions — separate from staff sessions on purpose.
#
# Staff tokens carry `id` and are checked against users.current_session_id;
# shopper tokens carry `cid` + `typ: 'customer'` and never resolve to a staff
# user, so a shopper token can't reach the admin API and vice versa.
module App
  module CustomerAuth
    module_function

    TTL = 30 * 24 * 60 * 60 # 30 days
    TYPE = 'customer'.freeze

    def issue(customer)
      payload = { cid: customer.id, typ: TYPE, exp: Time.now.to_i + TTL }
      JWT.encode(payload, secret, 'HS256')
    end

    # The signed-in customer for this request, or nil.
    def customer_for(authorization_header)
      token = authorization_header.to_s.sub(/\ABearer\s+/i, '').strip
      return nil if token.empty?

      claims = JWT.decode(token, secret, true, algorithm: 'HS256').first
      return nil unless claims['typ'] == TYPE

      App::Models::Customer.where(active: true)[claims['cid']]
    rescue JWT::DecodeError
      nil
    end

    def secret
      ENV.fetch('JWT_SECRET')
    end
  end
end
