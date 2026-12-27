DefinitionBlock ("", "SSDT", 2, "USR", "LIDTEST", 1)
{
    Scope (\_SB)
    {
        Name (OPEN, One)
        Device (LID)
        {
            Name (_HID, EisaId ("PNP0C0D"))
            Method (_LID) { Return (OPEN) }
        }

        // Linux evaluates _STA when the status file of a device is read, which is how the guest moves the lid.
        Device (LCLS)
        {
            Name (_HID, "USRL0001")
            Method (_STA, 0, Serialized)
            {
                OPEN = Zero
                Notify (LID, 0x80)
                Return (0x0F)
            }
        }
        Device (LOPN)
        {
            Name (_HID, "USRL0002")
            Method (_STA, 0, Serialized)
            {
                OPEN = One
                Notify (LID, 0x80)
                Return (0x0F)
            }
        }
    }
}
