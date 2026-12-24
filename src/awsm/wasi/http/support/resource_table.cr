require "sync/rw_lock"

# Shared WASI namespaces and resource management primitives.
#
# ```
# table = Awsm::WASI::ResourceTable(String).new
# handle = table.add("resource")
# ```
module Awsm::WASI
  # Thread-safe resource table for managing WASI resource handles.
  #
  # In WASI (Preview 1, Preview 2, and Preview 3), resources are opaque `UInt32`
  # handles referring to host-managed objects such as file descriptors, streams,
  # directories, pollables, and sockets.
  #
  # ## Thread Safety
  #
  # Synchronizes concurrent access using `Sync::RWLock`.
  #
  # ## Usage
  #
  # ```
  # table = Awsm::WASI::ResourceTable(String).new
  # handle = table.add("example")
  # table.get(handle)    # => "example"
  # table.remove(handle) # => "example"
  # ```
  class ResourceTable(T)
    @next_handle : UInt32
    @resources : Hash(UInt32, T)
    @lock : Sync::RWLock

    # Acquires an exclusive write lock on the resource table and yields to the block.
    #
    # Returns the value returned by the block.
    private def with_lock(&block)
      @lock.write { yield }
    end

    # Acquires a shared read lock on the resource table and yields to the block.
    #
    # Returns the value returned by the block.
    private def with_read_lock(&block)
      @lock.read { yield }
    end

    # Create a new resource table
    #
    # Handles start at 1, as 0 is reserved for invalid/null handles.
    def initialize
      @next_handle = 1_u32 # Start at 1, 0 is reserved/invalid
      @resources = {} of UInt32 => T
      @lock = Sync::RWLock.new
    end

    # Add a resource to the table and return its handle
    #
    # The handle is a monotonically increasing unsigned integer that
    # uniquely identifies the resource within this table.
    #
    # ```
    # handle = table.add(my_resource) # => 1
    # ```
    def add(resource : T) : UInt32
      with_lock do
        handle = @next_handle
        @next_handle += 1
        @resources[handle] = resource
        handle
      end
    end

    # Get a resource by handle, returning `nil` if not found
    #
    # ```
    # if resource = table.get(handle)
    #   # Use resource
    # else
    #   # Handle not found
    # end
    # ```
    def get(handle : UInt32) : T?
      with_lock do
        @resources[handle]?
      end
    end

    # Get a resource by handle, raising if not found
    #
    # Use this when you expect the handle to be valid and want to
    # fail fast if it's not.
    #
    # ```
    # resource = table.get!(handle) # Raises if handle is invalid
    # ```
    def get!(handle : UInt32) : T
      with_lock do
        resource = @resources[handle]?
        raise "Invalid resource handle: #{handle}" unless resource
        resource
      end
    end

    # Remove a resource from the table by handle
    #
    # Returns the removed resource, or `nil` if the handle wasn't found.
    # This is typically used when closing or destroying a resource.
    #
    # ```
    # if resource = table.remove(handle)
    #   resource.close # Clean up the resource
    # end
    # ```
    def remove(handle : UInt32) : T?
      with_lock do
        @resources.delete(handle)
      end
    end

    # Check if a handle exists in the table
    #
    # ```
    # table.has?(handle) # => true or false
    # ```
    def has?(handle : UInt32) : Bool
      with_lock do
        @resources.has_key?(handle)
      end
    end

    # Get the number of resources currently in the table
    #
    # ```
    # table.size # => 3
    # ```
    def size : Int32
      with_lock do
        @resources.size
      end
    end

    # Remove all resources from the table
    #
    # Note: This does not call any cleanup methods on the resources.
    # Callers should ensure proper resource cleanup before clearing.
    #
    # ```
    # table.clear
    # ```
    def clear
      with_lock do
        @resources.clear
      end
    end
  end
end
