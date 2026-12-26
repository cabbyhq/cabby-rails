require "test_helper"

# Tokens the server identifies a client with, without calling the app's connect: HS256, the
# identifiers string connect would answer in `ext`, the expiry in `exp`.
class JwtTest < ActionDispatch::IntegrationTest
  test "ext holds the identifiers string connect answers for the same user" do
    answered = connect!(cookie: login_cookies(user_id: 1), headers: { "x-tenant" => "acme" })["identifiers"]

    with_cabby_config(secret: "s3cret") do
      claims = decode(Cabby.jwt(current_user: User.find(1), tenant: "acme"), "s3cret")

      assert_equal answered, claims["ext"]
    end
  end

  test "the header names HS256, and exp is jwt_ttl seconds from now" do
    freeze_time do
      with_cabby_config(secret: "s3cret") do
        token = Cabby.jwt(tenant: "acme")

        assert_equal({ "alg" => "HS256", "typ" => "JWT" }, segment(token.split(".").first))
        assert_equal({ "ext" => '{"tenant":"acme"}', "exp" => Time.now.to_i + 3600 }, decode(token, "s3cret"))
      end
      with_cabby_config(secret: "s3cret", jwt_ttl: 60) do
        assert_equal Time.now.to_i + 60, decode(Cabby.jwt(tenant: "acme"), "s3cret")["exp"]
        assert_equal Time.now.to_i + 600, decode(Cabby.jwt(tenant: "acme", ttl: 10.minutes), "s3cret")["exp"]
      end
    end
  end

  test "signed with jwt_secret, else the secret" do
    with_cabby_config(secret: "app", jwt_secret: "tokens") do
      assert decode(Cabby.jwt(tenant: "acme"), "tokens")
    end
    with_cabby_config(secret: "app") do
      assert decode(Cabby.jwt(tenant: "acme"), "app")
    end
  end

  test "nil identifiers are left out, as connect leaves them out" do
    with_cabby_config(secret: "s3cret") do
      assert_equal '{"visit":3}', decode(Cabby.jwt(current_user: nil, visit: 3), "s3cret")["ext"]
    end
  end

  test "Global ID strings and symbols, alone or nested, are encoded as strings with no lookup" do
    with_cabby_config(secret: "s3cret") do
      assert_no_lookups do
        global_id_values.each do |value, read_back|
          assert_equal({ "tenant" => read_back }, JSON.parse(decode(Cabby.jwt(tenant: value), "s3cret")["ext"]))
        end
      end
    end
  end

  test "an identifier the connection does not declare is an error" do
    with_cabby_config(secret: "s3cret") do
      error = assert_raises(ArgumentError) { Cabby.jwt(user: User.find(1)) }

      assert_match(/user/, error.message)
      assert_match(/current_user, tenant, visit/, error.message)
    end
  end

  test "a ttl that is not a positive number of seconds is an error" do
    with_cabby_config(secret: "s3cret") do
      assert_raises(ArgumentError) { Cabby.jwt(tenant: "acme", ttl: 0) }
      assert_raises(ArgumentError) { Cabby.jwt(tenant: "acme", ttl: -5) }
    end
  end

  test "without a key it is a configuration error that names the settings" do
    with_cabby_config do
      error = assert_raises(Cabby::ConfigurationError) { Cabby.jwt(tenant: "acme") }

      assert_match(/jwt_secret or secret/, error.message)
      assert_match(/CABBY_JWT_SECRET, CABBY_SECRET/, error.message)
    end
    with_cabby_config(secret: "s3cret", jwt_secret: "none") do
      assert_raises(Cabby::ConfigurationError) { Cabby.jwt(tenant: "acme") }
    end
  end

  test "action_cable_with_jwt_meta_tag: the Action Cable URL with the token in jwt_param" do
    with_cabby_config(secret: "s3cret") do
      content = meta_content(render_inline("<%= action_cable_with_jwt_meta_tag(tenant: 'acme') %>"), "action-cable-url")
      url, token = content.split("?jid=")

      assert_equal ActionCable.server.config.mount_path, url
      assert_equal '{"tenant":"acme"}', decode(token, "s3cret")["ext"]
    end
  end

  test "action_cable_with_jwt_meta_tag keeps a query the URL has, and names the parameter jwt_param" do
    with_action_cable_url("wss://cable.example.com/cable?tenant=acme") do
      with_cabby_config(secret: "s3cret", jwt_param: "token") do
        content = meta_content(render_inline("<%= action_cable_with_jwt_meta_tag(visit: 1) %>"), "action-cable-url")

        assert_match %r{\Awss://cable\.example\.com/cable\?tenant=acme&token=[\w-]+\.[\w-]+\.[\w-]+\z}, content
      end
    end
  end

  test "cabby_token_meta_tag: the token alone" do
    with_cabby_config(secret: "s3cret") do
      token = meta_content(render_inline("<%= cabby_token_meta_tag(visit: 1) %>"), "cabby-token")

      assert_equal '{"visit":1}', decode(token, "s3cret")["ext"]
    end
  end

  private

  # The claims, once the signature is checked; written apart from the gem's encoder.
  def decode(token, key)
    header, payload, signature = token.split(".")

    assert_equal OpenSSL::HMAC.digest("SHA256", key, "#{header}.#{payload}"), base64url(signature), "signature"
    segment(payload)
  end

  def segment(part) = JSON.parse(base64url(part))

  def base64url(part) = "#{part.tr("-_", "+/")}#{"=" * (-part.size % 4)}".unpack1("m0")

  def render_inline(template) = ActionController::Base.render(inline: template)

  def meta_content(html, name)
    assert_match(/\A<meta name="#{name}" content="[^"]+"/, html)
    CGI.unescapeHTML(html[/content="([^"]+)"/, 1])
  end

  def with_action_cable_url(url)
    previous = ActionCable.server.config.url
    ActionCable.server.config.url = url
    yield
  ensure
    ActionCable.server.config.url = previous
  end
end
