//! `org.freedesktop.DBus.Properties` for the tray's objects, all of it read only.

const std = @import("std");
const bus = @import("bus");

const interface_name = "org.freedesktop.DBus.Properties";
const unknown = "org.freedesktop.DBus.Error.UnknownProperty";

/// Answers `call` when it is one of the properties of `interface` of `object`. That has
/// an enum `Property` of their names and `value(property, writer)`, which appends the
/// property as a variant. False when the call is not about properties.
pub fn serve(connection: *bus.Bus, call: bus.Message, interface: []const u8, object: anytype) bool {
    const Property = @TypeOf(object.*).Property;
    if (call.isMethodCall(interface_name, "Get")) {
        var args = connection.arguments(call, "ss") orelse return true;
        const asked = args.string().?;
        const property = std.meta.stringToEnum(Property, args.string().?);
        if (!std.mem.eql(u8, asked, interface) or property == null) {
            connection.refuse(call, unknown, "no such property");
            return true;
        }
        var reply = connection.replyTo(call);
        var out = reply.writer();
        object.value(property.?, &out);
        connection.post(&reply);
    } else if (call.isMethodCall(interface_name, "GetAll")) {
        var args = connection.arguments(call, "s") orelse return true;
        const asked = args.string().?;
        if (!std.mem.eql(u8, asked, interface)) {
            connection.refuse(call, "org.freedesktop.DBus.Error.UnknownInterface", "no such interface");
            return true;
        }
        var reply = connection.replyTo(call);
        var out = reply.writer();
        var all = out.open(.array, "{sv}");
        for (std.enums.values(Property)) |property| {
            var entry = all.open(.entry, null);
            entry.string(@tagName(property));
            object.value(property, &entry);
            all.close(&entry);
        }
        out.close(&all);
        connection.post(&reply);
    } else if (call.isMethodCall(interface_name, "Set")) {
        connection.refuse(call, "org.freedesktop.DBus.Error.PropertyReadOnly", "read only");
    } else return false;
    return true;
}
