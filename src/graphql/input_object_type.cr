require "./internal/fields"

module GraphQL::InputObjectType
  macro included
    macro finished
      include ::GraphQL::Internal::Fields
    end
  end
end

module GraphQL
  abstract class BaseInputObject
    macro inherited
      include ::GraphQL::InputObjectType
    end
  end
end
