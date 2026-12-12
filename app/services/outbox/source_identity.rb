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

    module_function

    def for(item)
      service_type = canonical_service_type(item.provider)

      {
        service_type:,
        service_instance: [service_type, item.source_service_instance.presence].compact.join(":"),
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
        parsed_service[:instance_name]&.underscore&.tr(" ", "_")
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
  end
end
