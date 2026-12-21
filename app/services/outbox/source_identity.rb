# frozen_string_literal: true

module Outbox
  # Builds the RDR #215 source identity shared by observation and mapping
  # rows so both record kinds agree on how a Base::SyncItem is identified.
  # The values are opaque to consumers: they must not be parsed by splitting
  # on `:` because segments may themselves contain colons.
  module SourceIdentity
    # Service types published under their canonical spelling, whatever
    # spelling the stored row was written with. A legacy row that spells its
    # service "GitHub" or "OmniFocus" must publish the same identity and the
    # same item key as a row spelled the canonical way, or TaskBridge Web
    # would treat the two as unrelated items.
    CANONICAL_SERVICE_TYPES = {
      "git_hub" => "github",
      "omni_focus" => "omnifocus"
    }.freeze

    # The permanent instance a service publishes when it has no configured
    # instance name (#222 owner decision). It is the owner-selected stable,
    # non-null placeholder every publishing path uses, so `service_instance`
    # is never bare and the idempotency keys that embed it stay stable. It
    # is a placeholder, not a discriminator: two unnamed deployments of the
    # same provider publish the same value.
    DEFAULT_INSTANCE = "default"

    module_function

    def for(item)
      service_type = canonical_service_type(item.provider)

      {
        service_type:,
        service_instance: [service_type, published_instance(item)].compact.join(":"),
        external_id: item.source_external_id.presence || item.external_id,
        source_url: item.source_url.presence || item.url
      }
    end

    # The identity the backfill publishes (#222). It is the identity the live
    # publication path already uses: TaskBridge Web correlates rows by
    # `item_key`, so a backfill-only identity would leave every baseline row
    # uncorrelated with the live rows that follow it, and every task would
    # arrive as brand new on the first live sync.
    def for_backfill(item)
      self.for(item)
    end

    # The published identity of a service that publishes no item of its own
    # (a sync-run summary): the same canonical service type and the same
    # permanent default instance an unnamed item publishes.
    def for_service(service_name)
      parsed_service = Base::Service.parse_service_name(service_name)
      service_type = canonical_class_type(parsed_service[:class_name])

      {
        service_type:,
        service_instance: [service_type, parsed_service[:instance_name].presence || DEFAULT_INSTANCE].compact.join(":")
      }
    end

    # The published item key for an identity: the canonical service
    # identifier, the external ID, and nothing else. It is the same key the
    # live publication path publishes for the item
    # (`Base::SyncItem#item_key`), so a backfilled baseline row correlates
    # with the live rows published for the same item.
    def item_key(identity)
      [service_identifier(identity), identity[:external_id]].compact.join(":")
    end

    def canonical_service_type(provider)
      identifier = Base::Service.service_identifier_for(provider)
      CANONICAL_SERVICE_TYPES.fetch(identifier, identifier)
    end

    # The published service identifier for a service name: the canonical
    # service type plus the underscored instance qualifier, matching
    # `Base::Service.service_identifier_for` for every canonically spelled
    # service name.
    def canonical_service_identifier(service_name)
      parsed_service = Base::Service.parse_service_name(service_name)

      [
        canonical_class_type(parsed_service[:class_name]),
        instance_qualifier(parsed_service[:instance_name])
      ].compact.join("_")
    end

    # The service identifier an identity stands for: the canonical service
    # type plus the underscored instance qualifier the identity's service
    # instance carries.
    def service_identifier(identity)
      canonical_service_identifier(identity.fetch(:service_instance))
    end

    def canonical_class_type(class_name)
      identifier = class_name.to_s.underscore.tr(" ", "_")
      CANONICAL_SERVICE_TYPES.fetch(identifier, identifier)
    end

    # The instance an item publishes: the instance it captured, or the one
    # its service name carries when the row predates the captured instance
    # column, or the permanent default instance when it has neither. The
    # fallback keeps the published identity consistent with the published
    # item key, which derives its instance from the same service name.
    def published_instance(item)
      item.source_service_instance.presence ||
        Base::Service.instance_name_for(item.service_name).presence ||
        DEFAULT_INSTANCE
    end

    # The instance qualifier the published item key carries. The permanent
    # default instance is a placeholder, not a discriminator: it qualifies the
    # published `service_instance` (and the idempotency keys that embed it)
    # but never forks the item key, so an unnamed service keeps publishing the
    # item key its live rows already carry.
    def instance_qualifier(instance_name)
      return if instance_name.blank?
      return if instance_name == DEFAULT_INSTANCE

      instance_name.underscore.tr(" ", "_")
    end
  end
end
