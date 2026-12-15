# frozen_string_literal: true

require "rails_helper"

RSpec.describe Outbox::SourceIdentity do
  def item_class(constant_name, provider)
    stub_const(constant_name, Class.new(Base::SyncItem) do
      define_singleton_method(:attribute_map) { {} }

      define_method(:provider) { provider }
      define_method(:external_data) { {} }
    end)
  end

  let(:asana_class) { item_class("SourceIdentitySpecAsanaItem", "Asana") }
  let(:github_class) { item_class("SourceIdentitySpecGithubItem", "Github") }

  before do
    asana_class
    github_class
  end

  def asana_item(service_name)
    asana_class.create!(title: "Buy milk", external_id: "asana-1", source_service_name: service_name)
  end

  describe ".for_backfill" do
    # #222 baselines must correlate with every live row the observation and
    # mapping emitters publish for the same item, so the backfill never mints
    # a backfill-only identity: it publishes exactly what `.for` resolves to.
    it "publishes the identity the live path already uses" do
      item = asana_item("Asana")

      expect(described_class.for_backfill(item)).to eq(described_class.for(item))
      expect(described_class.for_backfill(item)).to include(service_type: "asana", service_instance: "asana:default")
    end

    # Verified owner decision on #222 (comments 7334970352/7334982554): a
    # service configured without an instance name publishes the permanent
    # `<service_type>:default` instance — the minimum shape RDR #215 shows
    # (`omnifocus:default`) — never the bare service name. That default is
    # the owner-selected stable, non-null instance: it keeps every
    # publishing path emitting a populated `service_instance`. It is a
    # placeholder, not a discriminator — unnamed deployments of the same
    # provider all publish the same value, so only a configured instance
    # name separates two accounts of one provider. The prior contract
    # pinned the bare name; it is reversed here.
    it "qualifies an unnamed service with its permanent default instance" do
      item = asana_item("Asana")
      github_item = github_class.create!(title: "Buy milk", external_id: "issue-77", source_service_name: "Github")

      aggregate_failures do
        expect(described_class.for_backfill(item).fetch(:service_instance)).to eq("asana:default")
        expect(described_class.for_backfill(github_item).fetch(:service_instance)).to eq("github:default")
      end
    end

    # The default instance is a shared placeholder, not a per-deployment
    # discriminator: every unnamed item of a provider resolves to the same
    # value, so the identity shape provides no separation between unnamed
    # deployments of that provider — only a configured instance name does.
    it "resolves the same default instance for every unnamed item of a provider" do
      first = asana_item("Asana")
      second = asana_class.create!(title: "Buy bread", external_id: "asana-2", source_service_name: "Asana")

      aggregate_failures do
        expect(described_class.for_backfill(first).fetch(:service_instance)).to eq("asana:default")
        expect(described_class.for_backfill(second).fetch(:service_instance)).to eq("asana:default")
      end
    end

    # Non-null guarantee (docs/normalized-snapshot-field-support.md): a
    # freshly constructed item that has not gone through
    # `capture_source_identity` still publishes a populated instance, so
    # consumers must never see a nil — or bare — `service_instance`.
    it "populates the default instance before the item captures its source identity" do
      item = asana_class.new(title: "Buy milk", external_id: "asana-3", source_service_name: "Asana")

      expect(described_class.for(item).fetch(:service_instance)).to eq("asana:default")
    end

    # Stable keys (#222 owner decision): the default instance qualifies the
    # published identity but must not fork the item key — the identity-based
    # derivation and the live path's `Base::SyncItem#item_key` must keep
    # agreeing for an unnamed service, exactly as they already do for an
    # instance-qualified one.
    it "resolves the item key the live path publishes for an unnamed service" do
      item = asana_item("Asana")

      expect(described_class.item_key(described_class.for_backfill(item))).to eq(item.item_key)
    end

    # The live publication path publishes `member.item_key` (Base::SyncItem),
    # so the backfilled key is pinned against that derivation rather than
    # against another helper-derived value: an instance-qualified item makes
    # the two derivations differ if the backfill ever invents its own.
    it "publishes the item key the live path already uses" do
      item = asana_item("Asana:work")

      expect(described_class.item_key(described_class.for_backfill(item))).to eq(item.item_key)
    end

    it "keeps an instance the item already carries" do
      item = asana_item("Asana:work")

      expect(described_class.for_backfill(item)).to eq(described_class.for(item))
      expect(described_class.for_backfill(item)).to include(service_type: "asana", service_instance: "asana:work")
    end

    it "canonicalizes legacy double-camel class names (#222)" do
      item = github_class.create!(title: "Buy milk", external_id: "issue-1", source_service_name: "GitHub:repo-1")

      expect(described_class.for_backfill(item))
        .to include(service_type: "github", service_instance: "github:repo-1")
    end

    # The published item key is the correlation key TaskBridge Web matches
    # rows by, so a row stored with a legacy spelling of its service name must
    # publish the key a canonically spelled row publishes — otherwise TaskBridge
    # Web treats the two spellings of one item as unrelated items.
    it "publishes the same canonical item key for legacy and canonical spellings" do
      legacy_item = github_class.create!(title: "Buy milk", external_id: "issue-1", source_service_name: "GitHub:repo-1")
      canonical_item = github_class.create!(title: "Buy milk", external_id: "issue-1", source_service_name: "Github:repo-1")

      aggregate_failures do
        expect(legacy_item.item_key).to eq("github_repo_1:issue-1")
        expect(canonical_item.item_key).to eq("github_repo_1:issue-1")
        expect(described_class.item_key(described_class.for_backfill(legacy_item))).to eq("github_repo_1:issue-1")
        expect(described_class.item_key(described_class.for_backfill(canonical_item))).to eq("github_repo_1:issue-1")
      end
    end
  end

  describe ".canonical_service_type" do
    it "maps legacy class-name spellings onto one canonical service type" do
      expect(described_class.canonical_service_type("GitHub")).to eq("github")
      expect(described_class.canonical_service_type("OmniFocus")).to eq("omnifocus")
    end

    it "passes already-canonical spellings through unchanged" do
      expect(described_class.canonical_service_type("Github")).to eq("github")
      expect(described_class.canonical_service_type("Omnifocus")).to eq("omnifocus")
    end
  end
end
