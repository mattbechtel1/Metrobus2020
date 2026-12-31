require 'test_helper'

class MetroControllerTest < ActionDispatch::IntegrationTest
  test "should get buses" do
    get metro_busstops_url
    assert_response :success
  end

  test "should get bus" do
    get metro_busstop_url
    assert_response :success
  end

  test "should get stations" do
    get metro_stations_url
    assert_response :success
  end

  test "station predictions include alerts for the lines serving the station" do
    code = "TEST#{Process.pid}"
    cache = MetroController::CACHE
    trains = [{ "Line" => "BL" }, { "Line" => "OR" }, { "Line" => "BL" }, { "Line" => "No" }]
    cache.setex("dc-station-#{code}", 60, { "Trains" => trains }.to_json)
    original = %w[BLUE ORANGE].to_h { |line| [line, cache.lrange("dc-alert-#{line}", 0, -1)] }
    cache.del("dc-alert-BLUE", "dc-alert-ORANGE")
    cache.rpush("dc-alert-BLUE", ["Blue delay", "Shared alert"])
    cache.rpush("dc-alert-ORANGE", ["Shared alert"])

    get "/metro/station/#{code}"

    assert_response :success
    json = response.parsed_body
    assert_equal 4, json["Trains"].size
    assert_equal ["Blue delay", "Shared alert"], json["alerts"]
  ensure
    cache.del("dc-station-#{code}", "dc-alert-BLUE", "dc-alert-ORANGE")
    original&.each { |line, alerts| cache.rpush("dc-alert-#{line}", alerts) if alerts.any? }
  end

  test "bus alerts are cached whatever their entity id looks like" do
    cache = MetroController::CACHE
    routes = %w[UUID NUMERIC].map { |name| "TEST#{name}#{Process.pid}" }
    ids = ["3da29c49-a4e6-489a-92df-f47dd8297371", "12345"]
    bus_feed = alert_feed(ids.zip(routes))
    rail_feed = alert_feed([])
    refreshed_ttl = cache.ttl("dc-alert-times")
    cache.del("dc-alert-times")

    with_fetched_data(
      MetroController::BUS_ALERTS_URL => bus_feed,
      MetroController::RAIL_ALERTS_URL => rail_feed
    ) { get metro_alerts_url }

    assert_response :success
    routes.each do |route|
      assert_equal ["#{route} detour"], cache.lrange("dc-alert-#{route}", 0, -1)
    end
  ensure
    cache.del("dc-alert-times", *routes.map { |route| "dc-alert-#{route}" })
    cache.setex("dc-alert-times", refreshed_ttl, true) if refreshed_ttl&.positive?
  end

  private

  # Encodes a GTFS-RT alert feed from [entity id, route id] pairs
  def alert_feed(alerts)
    Transit_realtime::FeedMessage.new(
      header: { gtfs_realtime_version: "2.0" },
      entity: alerts.map do |id, route|
        {
          id: id,
          alert: {
            informed_entity: [{ route_id: route }],
            header_text: { translation: [{ text: "#{route} detour" }] }
          }
        }
      end
    ).encode
  end

  # Replaces MetroController's WMATA requests with canned responses, keyed by URL
  def with_fetched_data(responses)
    original = MetroController.instance_method(:fetch_data)
    MetroController.define_method(:fetch_data) { |url, _body| responses.fetch(url) }
    yield
  ensure
    MetroController.define_method(:fetch_data, original)
    MetroController.send(:private, :fetch_data)
  end

end
