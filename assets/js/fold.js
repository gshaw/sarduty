// Text as a search compares it: lowercase, with no accents, so "lefevre" finds Lefèvre. The
// same rule as Service.Like.fold/1.
export const fold = text => text.toLowerCase().normalize("NFD").replace(/[\u0300-\u036f]/g, "")
