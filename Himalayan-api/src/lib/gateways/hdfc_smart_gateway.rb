# HDFC SmartGateway (Juspay-powered) hosted checkout.
#
# Flow, and why it is shaped this way:
#
#   1. create_session  — we register the order and get back a payment link.
#   2. The BROWSER LEAVES our site for HDFC's payment page.
#   3. HDFC redirects to our return_url with signed parameters.
#   4. verify_signature proves the redirect really came from HDFC…
#   5. …and order_status asks HDFC directly what happened. Step 5 is the
#      authority, never step 4: a customer can pay and close the tab before
#      the redirect fires, and a redirect can be replayed. The signature only
#      establishes provenance; the status call establishes truth.
#
# ⚠️ FIELD NAMES ARE PROVISIONAL. This follows the documented SmartGateway /
# Juspay contract, but the bank issues per-merchant integration docs and some
# accounts differ (parameter casing, the `version` header, whether the return
# is a GET or a form POST). Verify against the client's own documentation and
# UAT credentials before going live — every place that needs checking is
# marked CONFIRM.
module App
  module Gateways
    class HdfcSmartGateway
      # UAT and production hosts. Overridable so a doc that names a different
      # host doesn't need a code change.
      UAT_BASE  = 'https://smartgatewayuat.hdfcbank.com'.freeze
      PROD_BASE = 'https://smartgateway.hdfcbank.com'.freeze

      # HDFC's terminal "the money moved" status. Anything else is pending,
      # failed or cancelled — we only mark an order paid on this one.
      CHARGED = 'CHARGED'.freeze

      # Statuses that mean "still in flight" — worth re-checking later rather
      # than declaring failed. CONFIRM against the doc's status table.
      PENDING_STATUSES = %w[
        NEW PENDING_VBV AUTHORIZING AUTHORIZED STARTED
      ].freeze

      class ConfigError < StandardError; end

      def self.configured?
        !ENV['HDFC_MERCHANT_ID'].to_s.strip.empty? &&
          !ENV['HDFC_API_KEY'].to_s.strip.empty?
      end

      def initialize
        @merchant_id  = ENV['HDFC_MERCHANT_ID'].to_s.strip
        @api_key      = ENV['HDFC_API_KEY'].to_s.strip
        @response_key = ENV['HDFC_RESPONSE_KEY'].to_s.strip
        # The payment page client id from the merchant dashboard. Some accounts
        # use the merchant id here. CONFIRM.
        @client_id    = ENV.fetch('HDFC_CLIENT_ID') { @merchant_id }
        @base         = ENV['HDFC_BASE_URL'].to_s.strip
        @base = (ENV['HDFC_ENV'].to_s.strip.downcase == 'production' ? PROD_BASE : UAT_BASE) if @base.empty?
        @base = @base.chomp('/')

        raise ConfigError, 'HDFC_MERCHANT_ID / HDFC_API_KEY are not set' unless self.class.configured?
      end

      attr_reader :base, :merchant_id

      # Whether we are pointed at the bank's test environment. Surfaced so the
      # checkout page can say so out loud — a test gateway that looks live is
      # how a store ends up shipping goods against play money.
      def uat?
        !@base.start_with?(PROD_BASE)
      end

      # Register an order and get the hosted payment page URL.
      #
      # `amount` is in RUPEES (a decimal string) — unlike Razorpay, which takes
      # paise. Getting this wrong by 100x is the classic first-day bug.
      def create_session(order:, return_url:)
        payload = {
          order_id:                 order.code,
          amount:                   format('%.2f', order.total.to_f),
          currency:                 order.currency || 'INR',
          customer_id:              customer_id_for(order),
          customer_email:           order.email.to_s,
          customer_phone:           order.phone.to_s,
          payment_page_client_id:   @client_id,
          action:                   'paymentPage',
          return_url:               return_url,
          description:              "Order #{order.code}",
          first_name:               order.customer.to_s.split(' ').first.to_s,
          last_name:                order.customer.to_s.split(' ')[1..]&.join(' ').to_s
        }

        status, body = post_json('/session', payload)

        unless success?(status) && body.is_a?(Hash)
          raise ConfigError, "session failed (HTTP #{status}): #{error_text(body)}"
        end

        # CONFIRM: hosted checkout returns payment_links.web. Accounts using the
        # SDK flow get sdk_payload instead, which is a different frontend.
        link = body.dig('payment_links', 'web') || body['payment_link'] || body.dig('links', 'web')
        raise ConfigError, "session response had no payment link: #{body.inspect[0, 300]}" if link.to_s.empty?

        { id: body['id'], payment_url: link, raw: body }
      end

      # Ask HDFC what actually happened. This is the authority for marking an
      # order paid — see the note at the top of the file.
      def order_status(order_code)
        status, body = get_json("/orders/#{CGI.escape(order_code.to_s)}")
        return nil unless success?(status) && body.is_a?(Hash)

        body
      end

      def charged?(status_body)
        status_body.is_a?(Hash) && status_body['status'].to_s.upcase == CHARGED
      end

      def pending?(status_body)
        status_body.is_a?(Hash) &&
          PENDING_STATUSES.include?(status_body['status'].to_s.upcase)
      end

      # Verify the signature on the redirect back from HDFC.
      #
      # The scheme (Juspay's): drop `signature` and `signature_algorithm`,
      # URL-encode every remaining key and value, sort by key, join as
      # `k=v&k=v`, HMAC-SHA256 with the response key, Base64. The signature
      # arrives URL-encoded, so it is unescaped before comparison.
      #
      # Returns false — never raises — when no response key is configured, so
      # an unconfigured install fails closed instead of accepting anything.
      def verify_signature(params)
        return false if @response_key.empty?

        raw = params['signature'].to_s
        return false if raw.empty?

        # HDFC sends the signature URL-encoded, but Rack has already decoded
        # the query string once. Decoding again would turn Base64's '+' into a
        # space and fail every valid signature — so accept either form rather
        # than betting on how many layers of encoding survived.
        candidates = [raw, CGI.unescape(raw)].uniq

        payload = params.reject { |k, _| %w[signature signature_algorithm].include?(k.to_s) }
        canonical = payload.
                    map { |k, v| [CGI.escape(k.to_s), CGI.escape(v.to_s)] }.
                    sort_by { |k, _| k }.
                    map { |k, v| "#{k}=#{v}" }.
                    join('&')

        expected = Base64.strict_encode64(
          OpenSSL::HMAC.digest('SHA256', @response_key, canonical)
        )

        # Constant-time compare: a plain == leaks the signature byte by byte.
        candidates.any? { |c| Rack::Utils.secure_compare(expected, c) }
      end

      private

      # Juspay wants a stable per-customer id. Email is the only durable
      # identifier a guest checkout has; fall back to the order so a customer
      # without one can still pay.
      def customer_id_for(order)
        email = order.email.to_s.strip
        email.empty? ? "guest_#{order.code}" : email
      end

      def success?(status)
        status.to_i >= 200 && status.to_i < 300
      end

      def error_text(body)
        return body.to_s[0, 300] unless body.is_a?(Hash)

        body['error_message'] || body['message'] || body['error'] || body.inspect[0, 300]
      end

      # API key as HTTP Basic username with an empty password — Juspay's scheme.
      def auth_header
        "Basic #{Base64.strict_encode64("#{@api_key}:")}"
      end

      def headers
        {
          'Authorization' => auth_header,
          'x-merchantid'  => @merchant_id,
          'Content-Type'  => 'application/json',
          'Accept'        => 'application/json'
        }
      end

      def post_json(path, payload)
        request(:post, path, json: payload)
      end

      def get_json(path)
        request(:get, path)
      end

      # HTTPX to match the rest of the app. Timeouts are explicit so a slow
      # bank can't hold a checkout request open indefinitely.
      def request(verb, path, **opts)
        url = "#{@base}/#{path.sub(%r{\A/}, '')}"
        resp = HTTPX.
               with(headers: headers,
                    timeout: { connect_timeout: 10, operation_timeout: 25 }).
               send(verb, url, **opts)

        if resp.respond_to?(:error) && resp.error
          App.logger.error("[hdfc] #{verb.to_s.upcase} #{path} failed: #{resp.error.message}")
          return [0, nil]
        end

        [resp.status.to_i, safe_json(resp.body.to_s)]
      rescue => e
        App.logger.error("[hdfc] #{verb.to_s.upcase} #{path} raised: #{e.class}: #{e.message}")
        [0, nil]
      end

      def safe_json(body)
        JSON.parse(body.to_s)
      rescue JSON::ParserError
        body
      end
    end
  end
end
