#!/usr/bin/python3
# Emulates org.gnome.Mutter.DisplayConfig over xrandr for CRD on KDE/X11.
import os, re, subprocess, time
import gi
gi.require_version('Gio','2.0')
from gi.repository import Gio, GLib

LOG = '/tmp/mutter_dc_shim.log'
def log(m):
    with open(LOG, 'a') as f:
        f.write(time.strftime('%T ') + str(m) + '\n')

ENV = {**os.environ, 'DISPLAY': ':0', 'XAUTHORITY': '/home/radxa/.Xauthority'}

def xrandr_state():
    # Returns connector, current (w,h), modes [(w,h,refresh)], scale
    out = subprocess.run(['xrandr','--query'], capture_output=True, text=True, env=ENV).stdout
    connector = None; cur = None; modes = []
    for line in out.splitlines():
        m = re.match(r'^(\S+) connected( primary)? (\d+)x(\d+)\+', line)
        if m:
            connector = m.group(1); cur = (int(m.group(3)), int(m.group(4))); continue
        m = re.match(r'^\s+(\d+)x(\d+)\s+([\d.]+)(\*?)\+?', line)
        if m and connector:
            modes.append((int(m.group(1)), int(m.group(2)), float(m.group(3))))
    return connector, cur, modes

IFACE_XML = '''
<node>
  <interface name="org.gnome.Mutter.DisplayConfig">
    <method name="GetCurrentState">
      <arg type="u" direction="out" name="serial"/>
      <arg type="a((ssss)a(siiddada{sv})a{sv})" direction="out" name="monitors"/>
      <arg type="a((iiduba(ssss)a{sv})a{sv})" direction="out" name="logical_monitors"/>
      <arg type="a{sv}" direction="out" name="properties"/>
    </method>
    <method name="ApplyMonitorsConfig">
      <arg type="u" direction="in" name="serial"/>
      <arg type="u" direction="in" name="method"/>
      <arg type="a((iiduba(ssss)a{sv})a{sv})" direction="in" name="logical_monitors"/>
      <arg type="a{sv}" direction="in" name="properties"/>
    </method>
    <signal name="MonitorsChanged"/>
    <property name="Version" type="u" access="read"/>
  </interface>
</node>
'''
NODE = Gio.DBusNodeInfo.new_for_xml(IFACE_XML)
IFACE = NODE.interfaces[0]
PATH = '/org/gnome/Mutter/DisplayConfig'

class Shim:
    def __init__(self):
        self.serial = 1
        self.conn, self.cur, self.modes = xrandr_state()
        log(('state', self.conn, self.cur, len(self.modes)))
        self.conn_id = Gio.bus_own_name(Gio.BusType.SESSION, 'org.gnome.Mutter.DisplayConfig',
            Gio.BusNameOwnerFlags.NONE, None, self._registered, None)

    def _registered(self, conn, name):
        conn.register_object(PATH, IFACE, self._call, self._get_prop, None)
        log('service registered')

    def _monitors_variant(self):
        c = self.conn or 'HDMI-1'
        modes = []
        for i,(w,h,r) in enumerate(self.modes):
            mid = '%dx%d@%.2f' % (w,h,r)
            modes.append((mid, w, h, r, 1.0, [1.0], {}))
        if not modes:
            modes = [('1280x1024@60.00',1280,1024,60.0,1.0,[1.0],{})]
        mon = ((c,'Radxa','A7A','0'), modes, {'display-name': GLib.Variant('s', c)})
        return [mon]

    def _logical_variant(self):
        c = self.conn or 'HDMI-1'
        return [((0,0,1.0,0,True,[(c,'Radxa','A7A','0')],{}),{})]

    def _get_prop(self, conn, sender, path, iface, prop):
        if prop == 'Version': return GLib.Variant('u', 2)
        return None

    def _call(self, conn, sender, path, iface, method, params, invocation):
        try:
            if method == 'GetCurrentState':
                s = self.serial
                log(('GetCurrentState', s))
                invocation.return_value(GLib.Variant('(ua((ssss)a(siiddada{sv})a{sv})a((iiduba(ssss)a{sv})a{sv})a{sv})',
                    (s, self._monitors_variant(), self._logical_variant(),
                     {'layout-mode': GLib.Variant('u',1)})))
            elif method == 'ApplyMonitorsConfig':
                serial, meth, logical, props = params.unpack()
                log(('ApplyMonitorsConfig', serial, meth, logical, dict(props)))
                self.serial += 1
                conn.emit_signal(None, PATH, iface, 'MonitorsChanged', None)
                invocation.return_value(None)
            else:
                invocation.return_dbus_error('org.freedesktop.DBus.Error.UnknownMethod', method)
        except Exception as e:
            log(('ERROR', repr(e)))
            invocation.return_dbus_error('org.freedesktop.DBus.Error.Failed', str(e))

shim = Shim()
GLib.MainLoop().run()
