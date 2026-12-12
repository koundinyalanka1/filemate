// Synchronous ABI for the Dart worker. Keep one uncached MTP session so object
// handles are only used with the device and session that supplied them.
#include <stdint.h>
#include <stdlib.h>
#include <time.h>
#include <sys/stat.h>
#include <string.h>
#include <pthread.h>
#include <libusb.h>
#include <libmtp.h>

typedef void (*emit_fn)(int kind, uint64_t id, uint64_t size, int64_t modified,
                        const char *name);
enum { SCAN, STORAGE, LIST, RECEIVE, RELEASE, UPLOAD, MKDIR, REMOVE_FILE, REMOVE_FOLDER, MOVE };
enum { USB_MTP, USB_ADB, VOLUME, FOLDER, FILE_ENTRY };

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static libusb_context *usb;
static LIBMTP_mtpdevice_t *phone;
static libusb_device *connected;
static uint64_t active_id;

static void release(void) {
  if (phone) LIBMTP_Release_Device(phone);
  if (connected) libusb_unref_device(connected);
  phone = NULL;
  connected = NULL;
  active_id = 0;
}

static uint64_t key(uint32_t bus, uint8_t addr, uint16_t vendor, uint16_t product) {
  return (uint64_t)bus << 40 | (uint64_t)addr << 32 |
         (uint64_t)vendor << 16 | product;
}

// Only inspect cached descriptors here. Don't issue MTP probes, claim USB
// interfaces or start a debugging session as a side effect of polling.
static int scan(emit_fn emit, uint64_t select) {
  libusb_device **devices;
  ssize_t count = libusb_get_device_list(usb, &devices);
  if (count < 0) return 1;
  LIBMTP_device_entry_t *known;
  int n;
  LIBMTP_Get_Supported_Devices_List(&known, &n);
  int present = 0;
  for (ssize_t i = 0; i < count; i++) {
    libusb_device *dev = devices[i];
    struct libusb_device_descriptor d;
    if (libusb_get_device_descriptor(dev, &d) || d.idVendor == 0x05ac) continue;
    uint64_t id = key(libusb_get_bus_number(dev), libusb_get_device_address(dev),
                      d.idVendor, d.idProduct);
    if (dev == connected && id == active_id) present = 1;
    if (select && id != select) continue;
    int mtp = 0, adb = 0;
    const char *label = NULL;
    for (int j = 0; j < n; j++) {
      if (known[j].vendor_id == d.idVendor && known[j].product_id == d.idProduct) {
        label = known[j].product;
        break;
      }
    }
    struct libusb_config_descriptor *cfg;
    if (libusb_get_active_config_descriptor(dev, &cfg) &&
        libusb_get_config_descriptor(dev, 0, &cfg)) continue;
    for (int j = 0; j < cfg->bNumInterfaces; j++) {
      const struct libusb_interface *iface = &cfg->interface[j];
      for (int k = 0; k < iface->num_altsetting; k++) {
        const struct libusb_interface_descriptor *alt = &iface->altsetting[k];
        if (alt->bInterfaceClass == 6 && alt->bInterfaceSubClass == 1 &&
            alt->bInterfaceProtocol == 1) mtp = 1;
        if (alt->bInterfaceClass == 0xff && alt->bInterfaceSubClass == 0x42 &&
            alt->bInterfaceProtocol == 1) adb = 1;
      }
    }
    libusb_free_config_descriptor(cfg);
    if (!mtp && !adb && !label) continue;
    if (select) {
      connected = libusb_ref_device(dev);
      active_id = id;
      present = 1;
      break;
    }
    // PTP cameras may share this interface. Let libmtp confirm on selection.
    emit(mtp || label ? USB_MTP : USB_ADB, id, 0, 0,
         label ? label : (adb ? "Android" : "USB device"));
  }
  libusb_free_device_list(devices, 1);
  if (!present) release();
  return select && !present ? 2 : 0;
}

static int open_phone(uint64_t id, emit_fn emit) {
  release();
  if (!id || scan(NULL, id)) return 2;
  LIBMTP_raw_device_t *raw = NULL;
  int count = 0;
  if (LIBMTP_Detect_Raw_Devices(&raw, &count) == LIBMTP_ERROR_NONE) {
    for (int i = 0; i < count; i++) {
      LIBMTP_device_entry_t *d = &raw[i].device_entry;
      if (key(raw[i].bus_location, raw[i].devnum, d->vendor_id, d->product_id) == id) {
        phone = LIBMTP_Open_Raw_Device_Uncached(&raw[i]);
        break;
      }
    }
  }
  free(raw);
  if (!phone || !phone->storage) {
    int error = phone ? 3 : 2;
    release();
    return error;
  }
  for (LIBMTP_devicestorage_t *s = phone->storage; s; s = s->next) {
    emit(VOLUME, s->id, s->MaxCapacity, 0,
         s->StorageDescription ? s->StorageDescription : "Storage");
  }
  return 0;
}

static int request(int op, uint64_t id, uint32_t storage, uint32_t object,
                   const char *path, const char *name, uint32_t source, emit_fn emit) {
  if (op == RELEASE) {
    release();
    return 0;
  }
  if (!usb) {
    if (libusb_init_context(&usb, NULL, 0)) return 1;
    LIBMTP_Init();
  }
  if (op == SCAN) return scan(emit, 0);
  if (op == STORAGE) return open_phone(id, emit);
  if (!phone || id != active_id) return 2;
  LIBMTP_Clear_Errorstack(phone);
  if (op == RECEIVE)
    return LIBMTP_Get_File_To_File(phone, object, path, NULL, NULL) ? 5 : 0;
  // The MTP root handle for writing is zero, while listing uses UINT32_MAX.
  uint32_t parent = object == LIBMTP_FILES_AND_FOLDERS_ROOT ? 0 : object;
  if (op == UPLOAD) {
    struct stat info;
    if (!name || !path || stat(path, &info) || !S_ISREG(info.st_mode)) return 6;
    LIBMTP_file_t *file = LIBMTP_new_file_t();
    if (!file) return 6;
    file->storage_id = storage;
    file->parent_id = parent;
    file->filesize = info.st_size;
    file->filename = strdup(name);
    file->filetype = LIBMTP_FILETYPE_UNKNOWN;
    file->modificationdate = info.st_mtime;
    int failed = !file->filename ||
      LIBMTP_Send_File_From_File(phone, path, file, NULL, NULL) || !file->item_id;
    if (!failed) emit(FILE_ENTRY, file->item_id, file->filesize, file->modificationdate, file->filename);
    LIBMTP_destroy_file_t(file);
    return failed ? 6 : 0;
  }
  if (op == MKDIR) {
    if (!name) return 6;
    char *copy = strdup(name);
    if (!copy) return 6;
    uint32_t folder = LIBMTP_Create_Folder(phone, copy, parent, storage);
    free(copy);
    if (!folder) return 6;
    emit(FOLDER, folder, 0, 0, name);
    return 0;
  }
  if (op == MOVE) {
    if (!source || source == UINT32_MAX || source == parent) return 7;
    return LIBMTP_Move_Object(phone, source, storage, parent) ? 7 : 0;
  }
  if (op == REMOVE_FILE || op == REMOVE_FOLDER) {
    // Never apply recursive deletion to an unverified tree. Recheck the
    // object immediately before removal, including hidden children.
    if (!object || object == UINT32_MAX || !name) return 8;
    LIBMTP_file_t *item = LIBMTP_Get_Filemetadata(phone, object);
    if (!item) return 8;
    int matches = item->filename && !strcmp(item->filename, name) &&
        item->storage_id == storage &&
        ((item->filetype == LIBMTP_FILETYPE_FOLDER) == (op == REMOVE_FOLDER));
    LIBMTP_destroy_file_t(item);
    if (!matches) return 8;
    if (op == REMOVE_FOLDER) {
      uint32_t *children = NULL;
      int count = LIBMTP_Get_Children(phone, storage, object, &children);
      free(children);
      if (count != 0) return 8;
    }
    return LIBMTP_Delete_Object(phone, object) ? 8 : 0;
  }
  if (op != LIST) return 4;
  LIBMTP_file_t *files = LIBMTP_Get_Files_And_Folders(phone, storage, object);
  if (!files && LIBMTP_Get_Errorstack(phone)) return 4;
  while (files) {
    LIBMTP_file_t *item = files;
    files = item->next;
    if (item->filename)
      emit(item->filetype == LIBMTP_FILETYPE_FOLDER ? FOLDER : FILE_ENTRY,
           item->item_id, item->filesize, item->modificationdate, item->filename);
    LIBMTP_destroy_file_t(item);
  }
  return 0;
}

__attribute__((visibility("default")))
int fm_usb(int op, uint64_t id, uint32_t storage, uint32_t object,
           const char *path, const char *name, uint32_t source, emit_fn emit) {
  pthread_mutex_lock(&lock);
  int result = request(op, id, storage, object, path, name, source, emit);
  pthread_mutex_unlock(&lock);
  return result;
}
