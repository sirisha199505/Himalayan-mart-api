# Outbound email. Every mail the app sends — order receipts, the owner's
# new-order notice, password resets — goes through here.
#
# The Mail gem's default delivery method is SMTP on localhost:25, which nothing
# in production listens on: `deliver!` raised Errno::ECONNREFUSED, the caller
# rescued it, and receipts vanished with only a log line. So delivery is now
# explicit — configured from env, and skipped loudly when it isn't set up.
module App
  module Mailer
    module_function

    # SMTP is on only when a host is set. Without it `deliver` short-circuits
    # rather than retrying a connection that cannot succeed.
    def configured?
      !host.empty?
    end

    def host;     ENV['SMTP_ADDRESS'].to_s.strip;  end
    def username; ENV['SMTP_USERNAME'].to_s.strip; end
    def password; ENV['SMTP_PASSWORD'].to_s;       end
    def port;     (ENV['SMTP_PORT'] || 587).to_i;  end

    def from_address
      ENV.fetch('EMAIL_FROM', 'noreply@himalayanfurnituremart.in')
    end

    # HELO domain: the sending domain, taken from EMAIL_FROM. Some providers
    # reject or spam-score mail whose HELO doesn't match the From domain.
    def helo_domain
      ENV['SMTP_DOMAIN'].to_s.strip.then do |explicit|
        explicit.empty? ? from_address.split('@').last.to_s : explicit
      end
    end

    def settings
      # Port 465 is implicit TLS; 587 (and 25) negotiate with STARTTLS.
      implicit_tls = port == 465
      {
        address:              host,
        port:                 port,
        domain:               helo_domain,
        user_name:            username.empty? ? nil : username,
        password:             username.empty? ? nil : password,
        authentication:       username.empty? ? nil : (ENV['SMTP_AUTH'] || 'plain'),
        enable_starttls_auto: !implicit_tls,
        tls:                  implicit_tls,
        # Without these a hung provider would hold the checkout request open.
        open_timeout:         10,
        read_timeout:         15
      }
    end

    # Called once at boot. Safe to call when SMTP isn't configured.
    def configure!
      unless configured?
        App.logger.warn('[mailer] SMTP_ADDRESS not set — outbound email is DISABLED')
        return false
      end

      opts = settings
      Mail.defaults { delivery_method :smtp, opts }
      App.logger.info("[mailer] SMTP ready: #{opts[:address]}:#{opts[:port]} as #{opts[:user_name] || 'anonymous'}")
      true
    end

    # Send one HTML mail. Returns true/false and never raises — a mail failure
    # must not roll back an order that is already saved. Failures are logged
    # with the recipient and subject so a missing receipt can be traced.
    def deliver(to:, subject:, html:)
      recipient = to.to_s.strip
      return false if recipient.empty?

      unless configured?
        App.logger.warn("[mailer] SKIPPED (SMTP not configured) to=#{recipient} subject=#{subject.inspect}")
        return false
      end

      sender = from_address
      Mail.new do
        from    sender
        to      recipient
        subject subject
        html_part do
          content_type 'text/html; charset=UTF-8'
          body html
        end
      end.deliver!

      App.logger.info("[mailer] sent to=#{recipient} subject=#{subject.inspect}")
      true
    rescue => e
      App.logger.error("[mailer] FAILED to=#{recipient} subject=#{subject.inspect}: #{e.class}: #{e.message}")
      false
    end
  end
end
